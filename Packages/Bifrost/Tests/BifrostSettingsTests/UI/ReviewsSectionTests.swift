import AppKit
import BifrostDailyUpdate
import BifrostFoundation
import BifrostReviews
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
        #expect(labels == ReviewsSettingsRow.allCases.map(\.rawValue))
    }

    // Each turn-on asks first with the texts of the Electron app. A Cancel keeps the setting off,
    // and with no confirm dialog a turn-on saves nothing. A turn-off asks nothing. Only the
    // confirmed turn-on of the automatic comment handling gives the consent to Reviews, one time.
    @Test(arguments: [ReviewsSection.Confirmed.watch, .autoFix])
    func eachTurnOnAsksFirstAndACancelKeepsItOff(_ setting: ReviewsSection.Confirmed) async throws {
        let p = try await SettingsParts()
        let consents = Consents()
        p.model.links.reviews = ReviewsLinks(confirmAutoFix: { consents.count += 1 })
        let section = ReviewsSection(model: p.model)
        let path = setting.setting
        // Address comments on my PRs automatically is on by default: it goes off first.
        #expect(await section.change(setting, to: false))
        #expect(p.store.settings[keyPath: path] == false)
        #expect(await section.change(setting, to: true) == false)
        #expect(p.store.settings[keyPath: path] == false)
        let asked = Asked()
        p.model.links.confirm = { asked.texts.append($0); return asked.answer }
        #expect(await section.change(setting, to: true) == false)
        #expect(asked.texts == [setting.confirm])
        #expect(p.store.settings[keyPath: path] == false)
        #expect(consents.count == 0)
        asked.answer = true
        #expect(await section.change(setting, to: true))
        #expect(p.store.settings[keyPath: path] == true)
        #expect(consents.count == (setting == .autoFix ? 1 : 0))
        // On again asks nothing and gives no consent, and nor does a turn-off.
        #expect(await section.change(setting, to: true))
        #expect(await section.change(setting, to: false))
        #expect(asked.texts.count == 2)
        #expect(consents.count == (setting == .autoFix ? 1 : 0))
        #expect(p.store.settings[keyPath: path] == false)
    }

    // Each turn-on of the settings of merge conflicts and of failing CI asks first. With no confirm
    // dialog, and after a Cancel, nothing saves and no link runs. A confirm saves and calls the
    // link of that setting one time. A turn-off saves at once and asks nothing.
    @Test(arguments: [ReviewsSection.Confirmed.resolveConflicts, .pushMerges, .fixCI])
    func eachTurnOnOfTheNewSettingsAsksFirst(_ setting: ReviewsSection.Confirmed) async throws {
        let p = try await SettingsParts()
        let links = LinkCalls()
        p.model.links.reviews = ReviewsLinks(
            confirmAutoFix: { links.calls.append(.autoFix) },
            confirmResolveConflicts: { links.calls.append(.resolveConflicts) },
            confirmPushMerges: { links.calls.append(.pushMerges) },
            confirmFixCI: { links.calls.append(.fixCI) })
        let section = ReviewsSection(model: p.model)
        let path = setting.setting
        #expect(p.store.settings[keyPath: path] == false)
        #expect(await section.change(setting, to: true) == false)
        #expect(p.store.settings[keyPath: path] == false)
        let asked = Asked()
        p.model.links.confirm = { asked.texts.append($0); return asked.answer }
        #expect(await section.change(setting, to: true) == false)
        #expect(asked.texts == [setting.confirm])
        #expect(p.store.settings[keyPath: path] == false && links.calls.isEmpty)
        asked.answer = true
        #expect(await section.change(setting, to: true))
        #expect(p.store.settings[keyPath: path] == true)
        #expect(links.calls == [setting])
        #expect(await section.change(setting, to: false))
        #expect(p.store.settings[keyPath: path] == false)
        #expect(asked.texts.count == 2 && links.calls == [setting])
    }

    // A gh login with no workflow scope: the confirm of the turn-on of the three settings that
    // push changes opens at once with the last answer that Bifrost knows, and has the warning
    // when the scope is missing. The read of the scopes runs on and holds nothing back: here it
    // waits at a gate until the confirm has ended. The watch setting has no warning and no read.
    @Test(
        arguments: [
            ReviewsSection.Confirmed.autoFix, .resolveConflicts, .pushMerges, .fixCI, .watch,
        ])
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
        #expect(steps.list == (warns ? ["check", "read"] : ["check"]))
        #expect(
            asked.texts.map(\.body).first?.hasSuffix("\n\n" + ReviewsSection.workflowScopeHint)
                == warns)
        gate.openAll()
        missing.value = false
        _ = await section.change(setting, to: true)
        #expect(asked.texts.last == setting.confirm)
    }

    // The hint under the three settings that push changes has the warning only while the setting
    // is on and the gh login has no workflow scope.
    @Test func theRowHintWarnsOnlyWhileTheSettingIsOnAndTheScopeIsMissing() {
        let hint = ReviewsSection.workflowScopeHint
        #expect(
            hint == "Your GitHub login can't push changes to workflow files, so a merge or fix "
                + "that touches one will fail. Run gh auth refresh -h github.com -s workflow in a "
                + "terminal to allow it.")
        func shown(_ setting: ReviewsSection.Confirmed, on: Bool, missing: Bool) -> String? {
            ReviewsSection.hint(setting, "own", isOn: on, workflowScopeMissing: missing)
        }
        #expect(shown(.autoFix, on: true, missing: true) == "own\n\n" + hint)
        #expect(shown(.resolveConflicts, on: true, missing: true) == "own\n\n" + hint)
        #expect(shown(.fixCI, on: true, missing: true) == "own\n\n" + hint)
        #expect(shown(.fixCI, on: false, missing: true) == "own")
        #expect(shown(.autoFix, on: false, missing: true) == "own")
        #expect(shown(.autoFix, on: true, missing: false) == "own")
        #expect(shown(.watch, on: true, missing: true) == "own")
    }

    // The settings of merge conflicts and of failing CI come straight after the automatic comment
    // handling, in this order, in the list of the rows and in the section.
    @Test func theRowsFollowAutoFixInOrder() async throws {
        let order: [ReviewsSettingsRow] = [.autoFix, .resolveConflicts, .pushMerges, .fixCI]
        let rows = ReviewsSettingsRow.allCases
        let first = try #require(rows.firstIndex(of: .autoFix))
        #expect(Array(rows[first...].prefix(4)) == order)
        let p = try await SettingsParts()
        let labels = await shownLabels(SectionRows(model: p.model, section: .reviews))
        let shown = try #require(labels.firstIndex(of: ReviewsSettingsRow.autoFix.rawValue))
        #expect(Array(labels[shown...].prefix(4)) == order.map(\.rawValue))
        #expect(labels.contains("Fix failing CI automatically"))
    }

    // The hints and the confirms of the settings of merge conflicts and of failing CI.
    // ReviewsRowsTests has their labels.
    @Test func theNewSettingsHaveTheirTexts() {
        #expect(
            ReviewsSection.resolveConflictsHint
                == "When one of your pull requests has conflicts, the agent resolves them and the "
                + "merge waits for you to push it.")
        #expect(
            ReviewsSection.pushMergesHint
                == "Bifrost pushes a resolved merge without waiting for you, unless something "
                + "needs a look.")
        #expect(
            ReviewsSection.fixCIHint
                == "When GitHub Actions fails on one of your pull requests, the agent fixes the "
                + "code or Bifrost re-runs the failed jobs.")
        let conflicts = ReviewsSection.resolveConflictsConfirm
        #expect(conflicts.title == "Resolve merge conflicts automatically?")
        #expect(conflicts.confirm == "Turn on" && conflicts.confirmAgain == nil)
        #expect(
            conflicts.body
                == "When GitHub says one of your pull requests has conflicts, Bifrost merges the "
                + "base branch into your branch in its own copy of the repository, and the agent "
                + "resolves the conflicts. Bifrost checks the result, and the merge waits on this "
                + "Mac until you push or discard it. It never rebases or force-pushes, and it "
                + "tries once for each new conflict. This includes pull requests that have "
                + "conflicts now.")
        let pushes = ReviewsSection.pushMergesConfirm
        #expect(pushes.title == "Push resolved merges automatically?")
        #expect(
            pushes.body
                == "Bifrost pushes the merge before you've seen it. It still waits for you if "
                + "something needs a look, such as a push that may dismiss an approval. Merges "
                + "that wait now stay until you push them.")
        #expect(ReviewsSection.Confirmed.pushMerges.confirm == pushes)
        let ci = ReviewsSection.fixCIConfirm
        #expect(ci.title == "Fix failing CI automatically?")
        #expect(ci.confirm == "Turn on" && ci.confirmAgain == nil)
        #expect(
            ci.body
                == "When GitHub Actions fails on one of your pull requests, the agent reads the "
                + "failed logs and your code. Bifrost then pushes the agent's fix to your branch, "
                + "or re-runs the failed jobs if the agent thinks they were flaky, and asks you "
                + "when the agent isn't sure. Each commit you push gets at most two fixes and one "
                + "re-run. This includes pull requests that are failing now.")
        #expect(ReviewsSection.Confirmed.resolveConflicts.confirm == conflicts)
        #expect(ReviewsSection.Confirmed.fixCI.confirm == ci)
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
        #expect(await section.removeClones() == false)
        let asked = Asked()
        p.model.links.confirm = { asked.texts.append($0); return asked.answer }
        #expect(await section.removeClones() == false)
        #expect(asked.texts == [ReviewsSection.removeClonesConfirm])
        #expect(removals.count == 0)
        asked.answer = true
        #expect(await section.removeClones() == false)
        #expect(removals.count == 1)
        #expect(p.model.error(of: row) == "Reviews is running in another copy of Bifrost.")
        removals.failure = nil
        #expect(await section.removeClones())
        #expect(removals.count == 2)
        #expect(p.model.error(of: row) == nil)
        let confirm = ReviewsSection.removeClonesConfirm
        #expect(confirm.title == "Remove all copies?")
        #expect(confirm.confirm == "Remove")
        #expect(confirm.body.hasPrefix("Bifrost will delete its copies of your repositories"))
        #expect(confirm.body.contains("review and request sessions"))
        #expect(confirm.body.contains("moves to Saved copies, and Bifrost keeps its copy of that "
            + "repository"))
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
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        let copy = SavedCopy(
            id: "7-x", pr: pr, reasons: [], folder: URL(filePath: "/saved/7-x/repo-a-7"))
        let asked = Asked()
        p.model.links.confirm = { asked.texts.append($0); return asked.answer }
        #expect(await section.deleteCopy(copy) == false)
        #expect(deleted.values.isEmpty)
        #expect(asked.texts.first?.body.contains("owner-a/repo-a#7") == true)
        #expect(asked.texts.first?.openFolder == "/saved/7-x/repo-a-7")
        asked.answer = true
        #expect(await section.deleteCopy(copy) == false)
        #expect(p.model.error(of: ReviewsSettingsRow.savedCopies.row) == "The disk is busy.")
        #expect(await section.deleteCopy(copy))
        #expect(deleted.values == ["7-x", "7-x"])
        #expect(p.model.error(of: ReviewsSettingsRow.savedCopies.row) == nil)
        #expect(ReviewsSection.copyLine(copy, size: 1_200_000_000).hasSuffix(". 1.2 GB"))
    }

    @Test func theConfirmsOnlyPromiseWhatHappens() {
        let watch = ReviewsSection.watchConfirm
        #expect(watch.title == "Watch GitHub?" && watch.confirm == "Turn on")
        #expect(
            watch.body
                == "Bifrost will use your gh login to check your review requests and your pull "
                + "requests every few minutes. When it needs the code of one, it makes its own "
                + "copy of the repository, and asks you to trust that copy once. When you click "
                + "Review, Claude Code reviews the pull request and Bifrost keeps the result on "
                + "this Mac until you send it. On your own pull requests, Bifrost does nothing by "
                + "itself unless you've turned that on and agreed to it, each kind of work on its "
                + "own. Bifrost sends a review or an approval only when you click to send it.")
        let autoFix = ReviewsSection.autoFixConfirm
        #expect(autoFix.title == "Address comments automatically?" && autoFix.confirm == "Turn on")
        #expect(
            autoFix.body
                == "When someone reviews one of your pull requests, the agent fixes or answers "
                + "each new comment. Bifrost then pushes the fixes to your branch, replies to each "
                + "comment and resolves its conversation. It never force-pushes, merges or "
                + "approves. Comments from before now wait until you choose Address now.")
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
        #expect(p.model.error(of: row) == "Use owner/repo or owner/*.")
        #expect(p.model.draftText(ReviewsSection.ignoreDraftID) == "not a repo")
        #expect(p.store.settings.reviewsIgnore.isEmpty)
        section.editIgnore(" Owner-A/Repo.B ")
        #expect(p.model.error(of: row) == nil)
        let saving = try #require(section.addIgnore())
        #expect(await saving.value)
        #expect(p.store.settings.reviewsIgnore == ["owner-a/repo.b"])
        #expect(await waitUntil { p.model.draftText(ReviewsSection.ignoreDraftID).isEmpty })
        section.editIgnore("OWNER-A/REPO.B")
        #expect(section.addIgnore() == nil)
        #expect(p.model.error(of: row) == "That repository is already in the list.")
        let full = (1...50).map { "owner-a/repo-\($0)" }
        #expect(await p.model.save(row) { $0.reviewsIgnore = full }.value)
        section.editIgnore("owner-b/*")
        #expect(section.addIgnore() == nil)
        #expect(p.model.error(of: row) == "You can keep up to 50 entries.")
        #expect(await section.removeIgnore("owner-a/repo-1").value)
        #expect(p.store.settings.reviewsIgnore == Array(full.dropFirst()))
        // The good save of the row clears the reason, and the field keeps its text.
        #expect(p.model.error(of: row) == nil)
        #expect(p.model.draftText(ReviewsSection.ignoreDraftID) == "owner-b/*")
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
            #expect(p.model.error(of: row) == why)
        }
        #expect(p.store.settings.reviewsFolders.isEmpty)
        section.editFolder(" \(home)/.foo/ ")
        let saving = try #require(section.addFolder())
        #expect(await saving.value)
        #expect(p.store.settings.reviewsFolders == ["~/.foo"])
        #expect(await waitUntil { p.model.draftText(ReviewsSection.folderDraftID).isEmpty })
        section.editFolder("~/.foo")
        #expect(section.addFolder() == nil)
        #expect(p.model.error(of: row) == AddedFolder.copy)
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
        #expect(BoardField.allCases.map(section.isTicked) == [true, true, false])
        #expect(await section.set(field: .title, on: true)?.value == true)
        let fields = p.store.settings.dailyUpdate?.ticketEdits.fields
        #expect(fields == [.criteria, .description, .title])
        #expect(await section.set(field: .criteria, on: false)?.value == true)
        #expect(p.store.settings.dailyUpdate?.ticketEdits.fields == [.description, .title])
        // The tools come from the board of the Daily update and its last read.
        let tools = ["mcp__board__get_item", "mcp__board__update_item", "mcp__board__set_ac"]
        p.model.dailyUpdate.inventory = MCPInventory(
            servers: [MCPServer(name: "board", status: "connected", tools: tools)], tools: tools)
        #expect(section.toolChoices(for: .criteria).map(\.value) == [""])
        let board = DailySource(server: "board", tools: ["mcp__board__get_item"])
        #expect(await p.model.save(row) { $0.dailyUpdate?.source = board }.value)
        #expect(
            section.toolChoices(for: .criteria).map(\.value)
                == ["", "mcp__board__update_item", "mcp__board__set_ac"])
        #expect(await section.choose(tool: "mcp__board__set_ac", for: .criteria)?.value == true)
        let picked = p.store.settings.dailyUpdate?.ticketEdits.tools
        #expect(picked == [.criteria: "mcp__board__set_ac"])
        #expect(await section.choose(tool: "", for: .criteria)?.value == true)
        #expect(p.store.settings.dailyUpdate?.ticketEdits.tools == [:])
        // A tool that isn't the board's is refused on the row, and nothing saves.
        #expect(section.choose(tool: "mcp__other__update_item", for: .title) == nil)
        #expect(p.model.error(of: row) == DailyUpdateRows.settingsReason)
        #expect(p.store.settings.dailyUpdate?.ticketEdits.tools == [:])
        #expect(p.store.settings.dailyUpdate?.source == board)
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
        #expect(section.toolChoices(for: .criteria).map(\.value) == [""])
        await section.findServers()
        #expect(reads.count == 1)
        #expect(p.model.dailyUpdate.inventory == inventory)
        #expect(
            section.toolChoices(for: .criteria).map(\.value) == ["", "mcp__board__update_item"])
        p.model.links.dailyUpdate = DailyUpdateLinks(readInventory: { .failed })
        await section.findServers()
        #expect(p.model.dailyUpdate.readError == DailyUpdateRows.readFailed)
        #expect(DailyUpdateRows.findServersButton == "Find servers")
    }

    // The row with where Explain doesn't ask is there only while Explain is on and there's one, and
    // Remove takes that one off for the card as well, as they share the store.
    @Test func theExplainRowTakesAlwaysBack() async throws {
        let p = try await SettingsParts()
        let section = ReviewsSection(model: p.model)
        let label = ReviewsSection.explainLabel
        #expect(section.explained.isEmpty)
        let first = try #require(RepoName("owner-a/repo-a"))
        let second = try #require(RepoName("owner-a/repo-b"))
        var choices = ExplainChoices()
        choices.always = [second, first]
        let kept = Recorder<ExplainChoices>()
        let store = ExplainStore(choices, keep: { kept.record($0) })
        p.model.links.reviews = ReviewsLinks(explain: store)
        #expect(section.explained == [first, second])
        #expect(await shownLabels(SectionRows(model: p.model, section: .reviews)).contains(label))
        section.removeExplained(first)
        #expect(store.choices.always == [second] && kept.values == [store.choices])
        section.removeExplained(second)
        #expect(await !shownLabels(SectionRows(model: p.model, section: .reviews)).contains(label))
    }
}

// The calls of the consent links of a test, in their order, by the setting of each link.
@MainActor
private final class LinkCalls {
    var calls: [ReviewsSection.Confirmed] = []
}

// The calls of the consent link or of the removal link of a test, and the failure that the
// removal gives.
@MainActor
private final class Consents {
    var count = 0
    var failure: String?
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
