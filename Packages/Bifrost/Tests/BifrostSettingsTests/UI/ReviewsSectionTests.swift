import AppKit
import BifrostDailyUpdate
import BifrostFoundation
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostSettings

// Settings > Pull requests (docs/behaviour/reviews.md, "Settings > Pull requests"): the rows and
// their order, the confirm of each turn-on of Watch GitHub and of the automatic work on the PRs of
// the user (comments, merge conflicts and failing CI), and the ignore list with the reasons of a
// refused entry. The tests that show views use a window that is never ordered front.
@MainActor
@Suite("Settings > Pull requests", .serialized, .testTimeLimit, .tags(.window))
struct ReviewsSectionTests {
    // The section shows one row for each label, in the order of the Electron app.
    @Test func theSectionShowsEachRowInItsOrder() async throws {
        let p = try await SettingsParts()
        let labels = await shownLabels(SectionRows(model: p.model, section: .reviews))
        expectEqual(labels, ReviewsSettingsRow.allCases.map(\.rawValue))
    }

    // Each turn-on asks first with the texts of the Electron app. A Cancel keeps the setting off,
    // and with no confirm dialog a turn-on saves nothing. A turn-off asks nothing. Only the
    // confirmed turn-on of the automatic comment handling gives the consent to Reviews, one time.
    @Test(arguments: [ReviewsSection.Confirmed.watch, .automatic(.autoFix)])
    func eachTurnOnAsksFirstAndACancelKeepsItOff(_ setting: ReviewsSection.Confirmed) async throws {
        let p = try await SettingsParts()
        let consents = Consents()
        p.model.links.reviews = ReviewsLinks(confirmed: { _ in consents.count += 1 })
        let section = ReviewsSection(model: p.model)
        let path = setting.setting
        // Address comments on my PRs automatically is on by default: it goes off first.
        #expect(await section.change(setting, to: false))
        expectEqual(p.store.settings[keyPath: path], false)
        await expectEqual(section.change(setting, to: true), false)
        expectEqual(p.store.settings[keyPath: path], false)
        let asked = Asked()
        p.model.links.confirm = { asked.texts.append($0); return asked.answer }
        await expectEqual(section.change(setting, to: true), false)
        expectEqual(asked.texts, [setting.confirm])
        expectEqual(p.store.settings[keyPath: path], false)
        expectEqual(consents.count, 0)
        asked.answer = true
        #expect(await section.change(setting, to: true))
        expectEqual(p.store.settings[keyPath: path], true)
        expectEqual(consents.count, (setting == .watch ? 0 : 1))
        // On again asks nothing and gives no consent, and nor does a turn-off.
        #expect(await section.change(setting, to: true))
        #expect(await section.change(setting, to: false))
        expectEqual(asked.texts.count, 2)
        expectEqual(consents.count, (setting == .watch ? 0 : 1))
        expectEqual(p.store.settings[keyPath: path], false)
    }

    // Each turn-on of the settings of merge conflicts and of failing CI asks first. With no confirm
    // dialog, and after a Cancel, nothing saves and no link runs. A confirm saves and calls the
    // link of that setting one time. A turn-off saves at once and asks nothing.
    @Test(arguments: AutomaticSwitch.allCases)
    func eachTurnOnOfTheNewSettingsAsksFirst(_ work: AutomaticSwitch) async throws {
        let p = try await SettingsParts()
        let links = LinkCalls()
        p.model.links.reviews = ReviewsLinks(confirmed: { links.calls.append($0) })
        let section = ReviewsSection(model: p.model)
        let setting = ReviewsSection.Confirmed.automatic(work)
        let path = setting.setting
        expectEqual(p.store.settings[keyPath: path], false)
        await expectEqual(section.change(setting, to: true), false)
        expectEqual(p.store.settings[keyPath: path], false)
        let asked = Asked()
        p.model.links.confirm = { asked.texts.append($0); return asked.answer }
        await expectEqual(section.change(setting, to: true), false)
        expectEqual(asked.texts, [setting.confirm])
        #expect(p.store.settings[keyPath: path] == false && links.calls.isEmpty)
        asked.answer = true
        #expect(await section.change(setting, to: true))
        expectEqual(p.store.settings[keyPath: path], true)
        expectEqual(links.calls, [work])
        #expect(await section.change(setting, to: false))
        expectEqual(p.store.settings[keyPath: path], false)
        #expect(asked.texts.count == 2 && links.calls == [work])
    }

    // A gh login with no workflow scope: the confirm of the turn-on of the three settings that
    // push changes opens at once with the last answer that Bifrost knows, and has the warning
    // when the scope is missing. The read of the scopes runs on and holds nothing back: here it
    // waits at a gate until the confirm has ended. The watch setting has no warning and no read.
    @Test(
        arguments: AutomaticSwitch.allCases.map(ReviewsSection.Confirmed.automatic) + [.watch])
    func theConfirmWarnsAboutTheWorkflowScope(_ setting: ReviewsSection.Confirmed) async throws {
        let p = try await SettingsParts()
        let steps = Steps()
        let missing = Missing()
        let gate = TestGate()
        p.model.links.reviews = ReviewsLinks(
            workflowScopeMissing: { steps.list.append("check"); return missing.value },
            readScopes: { steps.list.append("read"); await gate.pass() })
        let asked = Asked()
        p.model.links.confirm = { asked.texts.append($0); return false }
        let section = ReviewsSection(model: p.model)
        _ = await section.change(setting, to: false)
        steps.list = []
        missing.value = true
        _ = await section.change(setting, to: true)
        let warns = setting != .watch
        if warns { await gate.waitUntilHolding() }
        // The check ran before the read ended, and the read began.
        expectEqual(steps.list, (warns ? ["check", "read"] : ["check"]))
        expectEqual(
            asked.texts.map(\.body).first?.hasSuffix("\n\n" + ReviewsSection.workflowScopeHint),
            warns)
        gate.openAll()
        missing.value = false
        _ = await section.change(setting, to: true)
        expectEqual(asked.texts.last, setting.confirm)
    }

    // The hint under the three settings that push changes has the warning only while the setting
    // is on and the gh login has no workflow scope.
    @Test func theRowHintWarnsOnlyWhileTheSettingIsOnAndTheScopeIsMissing() {
        let hint = ReviewsSection.workflowScopeHint
        expectEqual(
            hint,
            "Your GitHub login can't push changes to workflow files, so a merge or fix "
                + "that touches one will fail. Run gh auth refresh -h github.com -s workflow in a "
                + "terminal to allow it.")
        func shown(_ setting: ReviewsSection.Confirmed, on: Bool, missing: Bool) -> String? {
            ReviewsSection.hint(setting, "own", isOn: on, workflowScopeMissing: missing)
        }
        expectEqual(shown(.automatic(.autoFix), on: true, missing: true), "own\n\n" + hint)
        expectEqual(shown(.automatic(.resolveConflicts), on: true, missing: true), "own\n\n" + hint)
        expectEqual(shown(.automatic(.fixCI), on: true, missing: true), "own\n\n" + hint)
        expectEqual(shown(.automatic(.fixCI), on: false, missing: true), "own")
        expectEqual(shown(.automatic(.autoFix), on: false, missing: true), "own")
        expectEqual(shown(.automatic(.autoFix), on: true, missing: false), "own")
        expectEqual(shown(.watch, on: true, missing: true), "own")
    }

    // The settings of merge conflicts and of failing CI come straight after the automatic comment
    // handling, in this order, in the list of the rows and in the section.
    @Test func theRowsFollowAutoFixInOrder() async throws {
        let order: [ReviewsSettingsRow] = [.autoFix, .resolveConflicts, .pushMerges, .fixCI]
        let rows = ReviewsSettingsRow.allCases
        let first = try #require(rows.firstIndex(of: .autoFix))
        expectEqual(Array(rows[first...].prefix(4)), order)
        let p = try await SettingsParts()
        let labels = await shownLabels(SectionRows(model: p.model, section: .reviews))
        let shown = try #require(labels.firstIndex(of: ReviewsSettingsRow.autoFix.rawValue))
        expectEqual(Array(labels[shown...].prefix(4)), order.map(\.rawValue))
        #expect(labels.contains("Fix failed checks automatically"))
    }

    // The hints and the confirms of the settings of merge conflicts and of failing CI.
    // ReviewsRowsTests has their labels.
    @Test func theNewSettingsHaveTheirTexts() {
        expectEqual(
            ReviewsSection.resolveConflictsHint,
            "The merge waits until you push it.")
        expectEqual(
            ReviewsSection.pushMergesHint,
            "Pushes without asking, unless something requires attention.")
        expectEqual(
            ReviewsSection.fixCIHint,
            "Pushes a fix or re-runs the failed jobs.")
        let conflicts = ReviewsSection.resolveConflictsConfirm
        expectEqual(conflicts.title, "Resolve merge conflicts automatically?")
        #expect(conflicts.confirm == "Turn on" && conflicts.confirmAgain == nil)
        expectEqual(
            conflicts.body,
            "Huginn merges the base branch in a separate copy and resolves the conflicts, once "
                + "for each new conflict. The merge stays on this Mac until you push or discard "
                + "it. Never rebases or force-pushes. Includes pull requests that have conflicts "
                + "now.")
        let pushes = ReviewsSection.pushMergesConfirm
        expectEqual(pushes.title, "Push resolved merges automatically?")
        expectEqual(
            pushes.body,
            "Merges are pushed before you see them, unless something requires attention, such as a "
                + "push that may dismiss an approval. Merges that are waiting now stay until you "
                + "push them.")
        expectEqual(ReviewsSection.Confirmed.automatic(.pushMerges).confirm, pushes)
        let ci = ReviewsSection.fixCIConfirm
        expectEqual(ci.title, "Fix failed checks automatically?")
        #expect(ci.confirm == "Turn on" && ci.confirmAgain == nil)
        expectEqual(
            ci.body,
            "When GitHub Actions fails, Huginn reads the logs and your code, then pushes a fix "
                + "to your branch or re-runs flaky jobs. Unclear cases become a question. At most "
                + "two fixes and one re-run for each commit you push. Includes pull requests that "
                + "are failing now.")
        expectEqual(ReviewsSection.Confirmed.automatic(.resolveConflicts).confirm, conflicts)
        expectEqual(ReviewsSection.Confirmed.automatic(.fixCI).confirm, ci)
    }

    // Remove all clones asks first with the text of the Electron app. A Cancel removes nothing,
    // and a failure shows on its row until a removal works.
    @Test func removeAllClonesAsksFirstAndShowsAFailure() async throws {
        let p = try await SettingsParts()
        let removals = Consents()
        removals.failure = "Reviews is running in another copy of Bifrost."
        p.model.links.reviews = ReviewsLinks(removeClones: {
            removals.count += 1
            return removals.failure
        })
        let section = ReviewsSection(model: p.model)
        let row = ReviewsSettingsRow.removeClones.row
        await expectEqual(section.removeClones(), false)
        let asked = Asked()
        p.model.links.confirm = { asked.texts.append($0); return asked.answer }
        await expectEqual(section.removeClones(), false)
        expectEqual(asked.texts, [ReviewsSection.removeClonesConfirm])
        expectEqual(removals.count, 0)
        asked.answer = true
        await expectEqual(section.removeClones(), false)
        expectEqual(removals.count, 1)
        expectEqual(p.model.error(of: row), "Reviews is running in another copy of Bifrost.")
        removals.failure = nil
        #expect(await section.removeClones())
        expectEqual(removals.count, 2)
        #expect(p.model.error(of: row) == nil)
        let confirm = ReviewsSection.removeClonesConfirm
        expectEqual(confirm.title, "Remove all copies?")
        expectEqual(confirm.confirm, "Remove")
        #expect(confirm.body.hasPrefix("Deletes Bifrost's copies of your repositories"))
        #expect(confirm.body.contains("Huginn's sessions"))
        #expect(
            confirm.body.contains(
                "moves to Saved copies, and the copy of that repository is kept"))
    }

    // Each identity shows once, with the repositories that have it.
    @Test func theClonesOfOneIdentityShareALine() throws {
        let names = try ["owner-c/repo-c", "owner-a/repo-a", "owner-b/repo-b"].map {
            try #require(RepoName($0))
        }
        let lines = ReviewsSection.identityLines([
            names[0]: "Me <me@example.com>", names[1]: "Me <me@example.com>", names[2]: "",
        ])
        expectEqual(lines.map(\.who), ["Me <me@example.com>", "Not set"])
        expectEqual(lines.map(\.repos), ["owner-a/repo-a, owner-c/repo-c", "owner-b/repo-b"])
        #expect(ReviewsSection.identityLines([:]).isEmpty)
    }

    // A clone that git can't read stays, and what the row says about it has the folder to show in
    // Finder, until it's closed or another removal fails for something else.
    @Test func aDamagedCloneHasItsFolderToShow() async throws {
        let p = try await SettingsParts()
        let folder = URL(filePath: "/repos/owner-a/repo-a", directoryHint: .isDirectory)
        p.model.links.reviews = ReviewsLinks(
            removeClones: { "git couldn't read it." }, damagedClones: { [folder] })
        p.model.links.confirm = { _ in true }
        let section = ReviewsSection(model: p.model)
        let row = ReviewsSettingsRow.removeClones.row
        #expect(p.model.errorFolders(of: row).isEmpty)
        await section.removeClones()
        expectEqual(p.model.errorFolders(of: row), [folder])
        p.model.closeError(row)
        #expect(p.model.errorFolders(of: row).isEmpty)
        await section.removeClones()
        p.model.links.reviews.damagedClones = { [] }
        await section.removeClones()
        #expect(p.model.error(of: row) != nil && p.model.errorFolders(of: row).isEmpty)
    }

    // Delete asks with the pull request and the reason, and a Cancel deletes nothing. A failure
    // shows on the row.
    @Test func deleteOfASavedCopyAsksFirst() async throws {
        let p = try await SettingsParts()
        let deleted = Recorder<String>()
        p.model.links.reviews = ReviewsLinks(
            copies: SavedCopiesLinks(delete: {
                deleted.record($0)
                return deleted.values.count == 1 ? "The disk is busy." : nil
            }))
        let section = ReviewsSection(model: p.model)
        let copy = SavedCopyRow(
            id: "7-x", title: "owner-a/repo-a#7", why: "1 commit that isn't on GitHub",
            shown: URL(filePath: "/saved/7-x/repo-a-7"), hasFolder: true)
        let asked = Asked()
        p.model.links.confirm = { asked.texts.append($0); return asked.answer }
        await expectEqual(section.deleteCopy(copy), false)
        #expect(deleted.values.isEmpty)
        expectEqual(
            asked.texts.first?.body,
            "owner-a/repo-a#7. This can't be undone. 1 commit that isn't on GitHub.")
        expectEqual(asked.texts.first?.openFolder, "/saved/7-x/repo-a-7")
        asked.answer = true
        await expectEqual(section.deleteCopy(copy), false)
        expectEqual(p.model.error(of: ReviewsSettingsRow.savedCopies.row), "The disk is busy.")
        #expect(await section.deleteCopy(copy))
        expectEqual(deleted.values, ["7-x", "7-x"])
        #expect(p.model.error(of: ReviewsSettingsRow.savedCopies.row) == nil)
        expectEqual(
            ReviewsSection.copyLine(copy, size: 1_200_000_000),
            "1 commit that isn't on GitHub. 1.2 GB")
    }

    @Test func theConfirmsOnlyPromiseWhatHappens() {
        let watch = ReviewsSection.watchConfirm
        #expect(watch.title == "Watch GitHub?" && watch.confirm == "Turn on")
        expectEqual(
            watch.body,
            "Checks your review requests and pull requests every few minutes with your gh login. "
                + "Repositories are copied to this Mac, and each copy asks for trust once. "
                + "Huginn's reviews start on a click and stay on this Mac until you send them. "
                + "Work on your own pull requests is only automatic where you turn it on.")
        let autoFix = ReviewsSection.autoFixConfirm
        #expect(autoFix.title == "Address comments automatically?" && autoFix.confirm == "Turn on")
        expectEqual(
            autoFix.body,
            "Huginn fixes or answers each new review comment. Fixes are pushed to your branch, "
                + "replies posted and conversations resolved. Never force-pushes, merges or "
                + "approves. Earlier comments wait for Address comments.")
        #expect(autoFix.confirmAgain == nil && watch.confirmAgain == nil)
    }

    // A bad entry, a copy in another case and an entry for a full list each show their reason
    // on the row before a save starts, and the field keeps its text. A new text clears the
    // reason. A good entry saves in its clean form, and Remove takes an entry out.
    @Test func aBadIgnoreEntryShowsItsReason() async throws {
        let p = try await SettingsParts()
        let section = ReviewsSection(model: p.model)
        let row = ReviewsSettingsRow.ignore.row
        section.editIgnore("not a repo")
        #expect(section.addIgnore() == nil)
        expectEqual(p.model.error(of: row), "Use owner/repo or owner/*.")
        expectEqual(p.model.draftText(ReviewsSection.ignoreDraftID), "not a repo")
        #expect(p.store.settings.reviewsIgnore.isEmpty)
        section.editIgnore(" Owner-A/Repo.B ")
        #expect(p.model.error(of: row) == nil)
        let saving = try #require(section.addIgnore())
        #expect(await saving.value)
        expectEqual(p.store.settings.reviewsIgnore, ["owner-a/repo.b"])
        #expect(await waitUntil { p.model.draftText(ReviewsSection.ignoreDraftID).isEmpty })
        section.editIgnore("OWNER-A/REPO.B")
        #expect(section.addIgnore() == nil)
        expectEqual(p.model.error(of: row), "That repository is already in the list.")
        let full = (1...50).map { "owner-a/repo-\($0)" }
        #expect(await p.model.save(row) { $0.reviewsIgnore = full }.value)
        section.editIgnore("owner-b/*")
        #expect(section.addIgnore() == nil)
        expectEqual(p.model.error(of: row), "You can keep up to 50 entries.")
        #expect(await section.removeIgnore("owner-a/repo-1").value)
        expectEqual(p.store.settings.reviewsIgnore, Array(full.dropFirst()))
        // The good save of the row clears the reason, and the field keeps its text.
        #expect(p.model.error(of: row) == nil)
        expectEqual(p.model.draftText(ReviewsSection.ignoreDraftID), "owner-b/*")
    }

    // The folders that rounds may read work like the ignore list: a place with logins, a path that
    // leads nowhere and a copy show why on the row, and a good one saves and can be removed.
    @Test func aFolderThatCannotBeOpenedShowsWhy() async throws {
        let p = try await SettingsParts()
        // A made-up home with a folder, and a link to the place that keeps the SSH keys.
        let home = try #require(RealPath.of(p.folder.path)) + "/home"
        for name in [".foo", ".ssh"] {
            try FileManager.default.createDirectory(
                atPath: home + "/" + name, withIntermediateDirectories: true)
        }
        try FileManager.default.createSymbolicLink(
            atPath: home + "/link", withDestinationPath: home + "/.ssh")
        p.model.links.reviews.userHome = { URL(filePath: home, directoryHint: .isDirectory) }
        let section = ReviewsSection(model: p.model)
        let row = ReviewsSettingsRow.folders.row
        for (text, why) in [
            ("~/.ssh", AddedFolder.secret), ("~", AddedFolder.tooWide),
            ("~/link", AddedFolder.secret), ("~/gone", AddedFolder.missing),
        ] {
            section.editFolder(text)
            #expect(section.addFolder() == nil)
            expectEqual(p.model.error(of: row), why)
        }
        #expect(p.store.settings.reviewsFolders.isEmpty)
        section.editFolder(" \(home)/.foo/ ")
        let saving = try #require(section.addFolder())
        #expect(await saving.value)
        expectEqual(p.store.settings.reviewsFolders, ["~/.foo"])
        #expect(await waitUntil { p.model.draftText(ReviewsSection.folderDraftID).isEmpty })
        section.editFolder("~/.foo")
        #expect(section.addFolder() == nil)
        expectEqual(p.model.error(of: row), AddedFolder.copy)
        #expect(await section.removeFolder("~/.foo").value)
        #expect(p.store.settings.reviewsFolders.isEmpty)
    }

    // Ticket edits (docs/behaviour/reviews.md, "Ticket edits"): the acceptance criteria and the
    // description are ticked by default and the title isn't. Each tick and each write tool saves
    // at once in the Daily update block, next to the board, and "No tool" takes a tool away.
    @Test func theTitleIsOffByDefault() async throws {
        let p = try await SettingsParts()
        let section = ReviewsSection(model: p.model)
        let row = ReviewsSettingsRow.ticketEdits.row
        #expect(p.store.settings.dailyUpdate == nil)
        expectEqual(BoardField.allCases.map(section.isTicked), [true, true, false])
        await expectEqual(section.set(field: .title, on: true)?.value, true)
        let fields = p.store.settings.dailyUpdate?.ticketEdits.fields
        expectEqual(fields, [.criteria, .description, .title])
        await expectEqual(section.set(field: .criteria, on: false)?.value, true)
        expectEqual(p.store.settings.dailyUpdate?.ticketEdits.fields, [.description, .title])
        // The tools come from the board of the Daily update and its last read.
        let tools = ["mcp__board__get_item", "mcp__board__update_item", "mcp__board__set_ac"]
        p.model.dailyUpdate.inventory = MCPInventory(
            servers: [MCPServer(name: "board", status: "connected", tools: tools)], tools: tools)
        expectEqual(section.toolChoices(for: .criteria).map(\.value), [""])
        let board = DailySource(server: "board", tools: ["mcp__board__get_item"])
        #expect(await p.model.save(row) { $0.dailyUpdate?.source = board }.value)
        expectEqual(
            section.toolChoices(for: .criteria).map(\.value),
            ["", "mcp__board__update_item", "mcp__board__set_ac"])
        await expectEqual(section.choose(tool: "mcp__board__set_ac", for: .criteria)?.value, true)
        let picked = p.store.settings.dailyUpdate?.ticketEdits.tools
        expectEqual(picked, [.criteria: "mcp__board__set_ac"])
        await expectEqual(section.choose(tool: "", for: .criteria)?.value, true)
        expectEqual(p.store.settings.dailyUpdate?.ticketEdits.tools, [:])
        // A tool that isn't the board's is refused on the row, and nothing saves.
        #expect(section.choose(tool: "mcp__other__update_item", for: .title) == nil)
        expectEqual(p.model.error(of: row), DailyUpdateRows.settingsReason)
        expectEqual(p.store.settings.dailyUpdate?.ticketEdits.tools, [:])
        expectEqual(p.store.settings.dailyUpdate?.source, board)
    }

    // The row's Find servers runs the read of Settings > Daily update, so the pickers fill after
    // a launch without a visit to that section, and a failed read says why.
    @Test func findServersFillsThePickers() async throws {
        let p = try await SettingsParts()
        let tools = ["mcp__board__get_item", "mcp__board__update_item", "mcp__board__delete_item"]
        let inventory = MCPInventory(
            servers: [MCPServer(name: "board", status: "connected", tools: tools)], tools: tools)
        let reads = Consents()
        p.model.links.dailyUpdate = DailyUpdateLinks(readInventory: {
            reads.count += 1
            return .found(inventory)
        })
        let board = DailySource(server: "board", tools: ["mcp__board__get_item"])
        let saving = p.model.save(ReviewsSettingsRow.ticketEdits.row) { settings in
            DailyUpdateSection.change(&settings) { $0.source = board }
        }
        #expect(await saving.value)
        let section = ReviewsSection(model: p.model)
        #expect(p.model.dailyUpdate.inventory == nil)
        expectEqual(section.toolChoices(for: .criteria).map(\.value), [""])
        await section.findServers()
        expectEqual(reads.count, 1)
        expectEqual(p.model.dailyUpdate.inventory, inventory)
        expectEqual(
            section.toolChoices(for: .criteria).map(\.value), ["", "mcp__board__update_item"])
        p.model.links.dailyUpdate = DailyUpdateLinks(readInventory: { .failed })
        await section.findServers()
        expectEqual(p.model.dailyUpdate.readError, DailyUpdateRows.readFailed)
        expectEqual(DailyUpdateRows.findServersButton, "Find servers")
    }

    // The row with where Explain doesn't ask is there only while there's one, and Remove takes that
    // one off. ReviewsSettingsLinksTests has the store that it shares with the card.
    @Test func theExplainRowTakesAlwaysBack() async throws {
        let p = try await SettingsParts()
        let section = ReviewsSection(model: p.model)
        let label = ReviewsSection.explainLabel
        #expect(section.explained.isEmpty)
        let first = try #require(RepoName("owner-a/repo-a"))
        let second = try #require(RepoName("owner-a/repo-b"))
        let kept = Kept([first, second])
        p.model.links.reviews = ReviewsLinks(
            explain: ExplainLinks(
                always: { kept.repos }, remove: { repo in kept.repos.removeAll { $0 == repo } }))
        expectEqual(section.explained, [first, second])
        #expect(await shownLabels(SectionRows(model: p.model, section: .reviews)).contains(label))
        section.removeExplained(first)
        expectEqual(kept.repos, [second])
        section.removeExplained(second)
        #expect(await !shownLabels(SectionRows(model: p.model, section: .reviews)).contains(label))
    }
}

// The calls of the consent link of a test, in their order.
@MainActor
private final class LinkCalls {
    var calls: [AutomaticSwitch] = []
}

// The calls of the consent link or of the removal link of a test, and the failure that the
// removal gives.
@MainActor
private final class Consents {
    var count = 0
    var failure: String?
}

// Where Explain doesn't ask.
@MainActor
private final class Kept {
    var repos: [RepoName]

    init(_ repos: [RepoName]) { self.repos = repos }
}

// The order of the calls of the scope links, and the answer of the check.
@MainActor
private final class Steps {
    var list: [String] = []
}

@MainActor
private final class Missing {
    var value = false
}
