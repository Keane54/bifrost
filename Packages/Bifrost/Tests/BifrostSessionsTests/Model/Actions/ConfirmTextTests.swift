// The confirmation dialogs of Stop, Delete and Take control (docs/behaviour/actions.md,
// "Confirmations"): the texts for each row and check, and the click rule of the confirm button.
import BifrostFoundation
import BifrostTestSupport
import Testing

@testable import BifrostSessions

private let worktree = "/r/.claude/worktrees/fix-a"

private func row(
    name: String = "fix-a", claudeName: String? = nil, kind: SessionKind = .owned,
    cwd: String = worktree, state: SessionState = .idle,
    change: (inout SessionRow) -> Void = { _ in }
) -> SessionRow {
    var row = SessionRow.test(
        sessionId: "a", name: name, claudeName: claudeName, kind: kind, cwd: cwd, state: state)
    change(&row)
    return row
}

// A row with a local name, so each text names both names.
private let aliased = row(name: "my-alias", claudeName: "claude-a1") { $0.terminalApp = "Warp" }
private let bothNames = "my-alias (Claude Code name: claude-a1)"

private func check(
    branch: String? = "worktree-fix-a", changedFiles: UInt = 0, unmergedCommits: UInt = 0,
    worktree: String? = worktree
) -> WorktreeCheck {
    WorktreeCheck(
        branch: branch, changedFiles: changedFiles, unmergedCommits: unmergedCommits,
        worktree: worktree)
}

private func delete(_ check: DeleteCheck, _ row: SessionRow = row()) -> ConfirmText? {
    Confirm.text(.delete(check), row)
}

// The sentence for changed files: claude rm keeps such a worktree.
private let keeps =
    "A worktree with uncommitted changes can't be deleted. Commit or discard them first."
private let plainDelete = "Removes the session from Claude Code and Bifrost."

@Suite("the confirmation texts")
struct ConfirmTextTests {
    @Test func stopAsksOnlyForAWorkingSession() {
        for state in [SessionState.idle, .needsYou, .error, .parked] {
            #expect(Confirm.text(.stop, row(state: state)) == nil)
        }
        expectEqual(
            Confirm.text(.stop, row(state: .working)),
            ConfirmText(
                title: "Stop session",
                body: "fix-a is working right now. Stop it anyway? The current turn will end.",
                confirm: "Stop session"))
    }

    // Once its box was looked at, a session that waits for its agents works on as far as the row
    // knows, though there's no turn that would end.
    @Test func stopNamesTheAgentsOfASessionThatWasLookedAt() {
        let row = row(state: .working) {
            $0.activity.state = .waitingForAgents
            $0.activity.agents = [SessionAgent(id: "a")]
        }
        expectEqual(
            Confirm.text(.stop, row)?.body, "1 agent is still working. Stop anyway?")
    }

    // The row itself doesn't work, whatever box it has, and the agents would go with it.
    @Test(arguments: [
        (.waitingForAgents, [.working], "1 agent is"),
        (.waitingForAgents, [.working, .finished, .working, .working], "3 agents are"),
        (.waitingForAgents, [], "Its agents are"),
        // One agent waits for you while the others work on.
        (.approval, [.approval, .working, .working], "2 agents are"),
        (.question, [.working], "1 agent is"),
        (.error, [.working], "1 agent is"),
        (.approval, [.approval], nil),
        (.approval, [.approval, .finished, .inactive], nil),
        // The end of this agent got lost.
        (.finished, [.working], nil),
        (.finished, [], nil),
    ] as [(SessionActivity.State, [SessionAgent.State], String?)])
    func stopAsksWhileOnlyTheAgentsWork(
        state: SessionActivity.State, agents: [SessionAgent.State], who: String?
    ) {
        let row = row(state: .needsYou) {
            $0.activity.state = state
            $0.activity.agents = agents.enumerated().map { SessionAgent(id: "a\($0)", state: $1) }
        }
        expectEqual(
            Confirm.text(.stop, row),
            who.map {
                ConfirmText(
                    title: "Stop session", body: "\($0) still working. Stop anyway?",
                    confirm: "Stop session")
            })
    }

    @Test func eachTextNamesBothNamesWhenALocalNameExists() {
        var working = aliased
        working.state = .working
        expectEqual(
            Confirm.text(.stop, working)?.body,
            "\(bothNames) is working right now. Stop it anyway? The current turn will end.")
        let delete = delete(.unchecked, aliased)
        expectEqual(
            delete?.body,
            "Removes the session from Claude Code and Bifrost.")
        expectEqual(delete?.title, "Delete \(bothNames)")
        expectEqual(
            Confirm.text(.takeControl, aliased)?.body,
            "This closes the session \(bothNames) in Warp and moves it into Bifrost.")
    }

    @Test(arguments: [SessionState.idle, .working, .needsYou, .error, .parked])
    func deleteAlwaysAsks(state: SessionState) {
        #expect(delete(.unchecked, row(state: state)) != nil)
    }

    @Test func deleteWithNoUnmergedWorkGivesThePlainText() {
        let plain = ConfirmText(title: "Delete fix-a", body: plainDelete, confirm: "Delete session")
        expectEqual(delete(.unchecked), plain)
        // A folder that is not a worktree has no unmerged work to show, whatever the counts.
        expectEqual(delete(.checked(check(changedFiles: 4, worktree: nil))), plain)
    }

    // The check doesn't count ignored files, so the text has to say that they go too.
    @Test func deleteOfACleanWorktreeSaysThatTheWorktreeGoes() {
        expectEqual(
            delete(.checked(check())),
            ConfirmText(
                title: "Delete fix-a",
                body: "\(plainDelete) The worktree is deleted too, with any ignored files.",
                confirm: "Delete session"))
    }

    @Test func deleteWithUnmergedWorkGivesTheCountsAndAsksAgain() {
        expectEqual(
            delete(.checked(check(changedFiles: 3, unmergedCommits: 2))),
            ConfirmText(
                title: "Delete fix-a",
                body: "2 commits that are not merged and 3 changed files on "
                    + "worktree-fix-a. \(keeps)",
                confirm: "Delete session", confirmAgain: "Delete anyway", openFolder: worktree))
    }

    @Test func theDeleteTitleNamesTheSessionForEachCheck() {
        let checks: [DeleteCheck] = [
            .unchecked, .failed, .shared, .checked(check()), .checked(check(unmergedCommits: 1)),
        ]
        for check in checks {
            expectEqual(delete(check)?.title, "Delete fix-a")
            expectEqual(delete(check)?.confirm, "Delete session")
        }
        let named = row(name: "bifrost-a1b2")
        expectEqual(delete(.unchecked, named)?.title, "Delete bifrost-a1b2")
        expectEqual(delete(.failed, named)?.title, "Delete bifrost-a1b2")
    }

    @Test func deleteUsesTheSingularAndLeavesOutAZeroPart() {
        expectEqual(
            delete(.checked(check(unmergedCommits: 1)))?.body,
            "1 commit that is not merged on worktree-fix-a.")
        expectEqual(
            delete(.checked(check(changedFiles: 1, unmergedCommits: 1)))?.body,
            "1 commit that is not merged and 1 changed file on "
                + "worktree-fix-a. \(keeps)")
        expectEqual(
            delete(.checked(check(changedFiles: 1)))?.body,
            "1 changed file on worktree-fix-a. \(keeps)")
        expectEqual(
            delete(.checked(check(branch: nil, unmergedCommits: 1)))?.body,
            "1 commit that is not merged in its worktree.")
    }

    @Test func deleteNamesTheKeptWorktreeOnlyForChangedFiles() {
        expectEqual(
            delete(.checked(check(changedFiles: 75, unmergedCommits: 1)))?.body,
            "1 commit that is not merged and 75 changed files on "
                + "worktree-fix-a. \(keeps)")
        let checks: [DeleteCheck] = [
            .checked(check(unmergedCommits: 3)), .checked(check()), .failed, .unchecked, .shared,
        ]
        for check in checks {
            expectEqual(delete(check)?.body.contains(keeps), false)
        }
    }

    @Test func aFailedCheckSaysSoAndAsksAgain() {
        expectEqual(
            delete(.failed),
            ConfirmText(
                title: "Delete fix-a",
                body: "Couldn't check for unmerged work.",
                confirm: "Delete session", confirmAgain: "Delete anyway", openFolder: worktree))
        // A plain folder has no worktree to open.
        #expect(delete(.failed, row(cwd: "/p")) != nil)
        #expect(delete(.failed, row(cwd: "/p"))?.openFolder == nil)
    }

    // A stopped session reports its start folder, so the worktree comes from the stored one.
    @Test func aFailedCheckOpensTheStoredWorktreeOfAStoppedSession() {
        let stopped = row(cwd: "/r", state: .parked) {
            $0.branch = "main"
            $0.worktree = worktree
        }
        expectEqual(delete(.failed, stopped)?.openFolder, worktree)
    }

    // claude rm keeps the transcript file, so the text names only Claude Code and Bifrost.
    @Test func theDeleteTextDoesNotSayThatTheConversationGoes() {
        for check in [DeleteCheck.unchecked, .checked(check()), .shared] {
            expectEqual(delete(check)?.body.contains("conversation"), false)
        }
    }

    @Test func takeControlNamesTheTerminalApp() {
        let external = row(kind: .external) { $0.terminalApp = "Warp" }
        expectEqual(
            Confirm.text(.takeControl, external),
            ConfirmText(
                title: "Take control",
                body: "This closes the session in Warp and moves it into Bifrost.",
                confirm: "Take control"))
        for app in [nil, ""] {
            let unknown = row(kind: .external) { $0.terminalApp = app }
            expectEqual(
                Confirm.text(.takeControl, unknown)?.body,
                "This closes the session in its terminal and moves it into Bifrost.")
        }
    }

    // Another session uses the folder, so the Delete keeps it, runs no check and asks once.
    @Test func deleteInASharedFolderSaysThatBifrostKeepsIt() {
        let first = "The folder is kept, another session uses it."
        let later =
            "Removed from the list now, and from Claude Code with the last session in this folder."
        expectEqual(
            delete(.shared, aliased),
            ConfirmText(
                title: "Delete \(bothNames)", body: "\(first) \(later)",
                confirm: "Delete session"))
    }

    // A bidi control could reverse the rest of the text, so the names, the branch and the
    // terminal app of a text lose the hidden characters of a name.
    @Test func aNameOrABranchShowsWithoutHiddenCharacters() {
        let tricky = row(name: "fix\u{202E}-a", claudeName: "claude\u{200B}-a1") {
            $0.kind = .external
            $0.terminalApp = "Wa\u{2066}rp"
        }
        let name = "fix-a (Claude Code name: claude-a1)"
        expectEqual(delete(.unchecked, tricky)?.title, "Delete \(name)")
        expectEqual(
            Confirm.text(.takeControl, tricky)?.body,
            "This closes the session \(name) in Warp and moves it into Bifrost.")
        expectEqual(
            delete(.checked(check(branch: "main\u{061C}", unmergedCommits: 1)))?.body,
            "1 commit that is not merged on main.")
    }
}

@Suite("the confirm button")
struct ConfirmStepTests {
    private let once = ConfirmText(title: "Stop session", body: "b", confirm: "Stop session")
    private let twice = ConfirmText(
        title: "Delete fix-a", body: "b", confirm: "Delete session", confirmAgain: "Delete anyway")

    @Test func theSecondClickWaits500ms() {
        expectEqual(Confirm.againWait, .milliseconds(500))
    }

    @Test func aClickOnAPlainDialogConfirms() {
        let step = Confirm.step(.first, once, sinceAgain: .zero)
        expectEqual(step.label, "Stop session")
        #expect(step.resolve)
    }

    @Test func theFirstClickWithConfirmAgainChangesTheLabelAndDoesNotConfirm() {
        let step = Confirm.step(.first, twice, sinceAgain: .seconds(10))
        expectEqual(step.label, "Delete anyway")
        #expect(!step.resolve)
    }

    @Test func aSecondClickBefore500msDoesNotConfirm() {
        for wait in [Duration.zero, .milliseconds(499)] {
            let step = Confirm.step(.again, twice, sinceAgain: wait)
            expectEqual(step.label, "Delete anyway")
            #expect(!step.resolve)
        }
    }

    @Test func aSecondClickAt500msOrLaterConfirms() {
        for wait in [Duration.milliseconds(500), .seconds(2)] {
            let step = Confirm.step(.again, twice, sinceAgain: wait)
            expectEqual(step.label, "Delete anyway")
            #expect(step.resolve)
        }
    }

    @Test func theLabelOfEachStep() {
        expectEqual(Confirm.label(.first, twice), "Delete session")
        expectEqual(Confirm.label(.again, twice), "Delete anyway")
        expectEqual(Confirm.label(.first, once), "Stop session")
        expectEqual(Confirm.label(.again, once), "Stop session")
    }
}
