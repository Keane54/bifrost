// The Merge button of a My PRs row (docs/behaviour/reviews.md, "Merging"): the method it merges
// with, the methods of its arrow's menu, its texts, the fresh read of the PR after the confirm and
// the write that read allows.
import BifrostFoundation
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

private typealias R = Rows

// An edit of the fresh read's answer: the repository's fields, then the PR's.
private typealias Edit = (inout [String: JSONValue], inout [String: JSONValue]) -> Void

// A PR of the user that GitHub can merge now, in a repository with the settings.
private func clean(_ settings: MergeSettings) throws -> PullRequest {
    try R.pull(
        "owner-a/repo-a#1", mergeable: .mergeable, base: R.base, mergeStatus: .clean,
        mergeSettings: settings)
}

private func offer(_ method: MergeMethod, _ methods: [MergeMethod]) throws -> MergeOffer {
    MergeOffer(head: try R.commit("a"), base: "main", method: method, methods: methods)
}

// The answer of the fresh read: the PR open, ready, on the head and base of the offer, in a
// repository that allows a merge commit and a squash. The edit changes one field.
private func answer(_ edit: Edit = { _, _ in }) -> Data {
    var repository: [String: JSONValue] = [
        "squashMergeAllowed": true, "mergeCommitAllowed": true, "rebaseMergeAllowed": false,
    ]
    var pr: [String: JSONValue] = [
        "id": "PR_1", "state": "OPEN", "isDraft": false,
        "headRefOid": .string(String(repeating: "a", count: 40)), "baseRefName": "main",
        "mergeStateStatus": "CLEAN",
    ]
    edit(&repository, &pr)
    repository["pullRequest"] = .object(pr)
    return ReviewData.json(["data": ["repository": .object(repository)]])
}

private func fresh(_ data: Data) throws -> FreshMerge {
    try FreshMerge.decode(data).get()
}

@Suite("the Merge button", .testTimeLimit)
struct MergeRuleTests {
    // The button merges with the method GitHub's own button gives the viewer, as long as the
    // repository still allows it, and else with the first allowed method in GitHub's order. The
    // arrow's menu lists every allowed method in that order, and shows only when there's a choice.
    @Test func theButtonTakesTheViewersDefaultWithinWhatTheRepositoryAllows() throws {
        let all = MergeSettings(allowed: [.merge, .squash, .rebase], viewerDefault: .rebase)
        let every = try #require(MergeRule.offer(clean(all)))
        #expect(every == (try offer(.rebase, [.merge, .squash, .rebase])))
        #expect(every.hasChoice)
        let two = MergeSettings(allowed: [.merge, .rebase], viewerDefault: .merge)
        #expect(MergeRule.offer(try clean(two)) == (try offer(.merge, [.merge, .rebase])))
        // A default the repository no longer allows gives way to the first allowed method.
        let squashOnly = MergeSettings(allowed: [.squash], viewerDefault: .merge)
        let one = try #require(MergeRule.offer(clean(squashOnly)))
        #expect(one == (try offer(.squash, [.squash])))
        #expect(!one.hasChoice)
        let rebaseOnly = MergeSettings(allowed: [.rebase], viewerDefault: .squash)
        #expect(MergeRule.offer(try clean(rebaseOnly))?.method == .rebase)
        let none = MergeSettings(allowed: [], viewerDefault: .merge)
        #expect(MergeRule.offer(try clean(none)) == nil)
    }

    // The button, the menu items and the confirm, which names the PR the way the app's other texts
    // do ("Owner/Repo#n") and its base branch, with no hidden character, so a branch can't pass
    // for another. The confirm's button is Merge, next to the dialog's own Cancel. A merge GitHub
    // took leaves a line in the Event log.
    @Test func theTexts() throws {
        let pr = try R.key("Owner-A/Repo-A#7")
        #expect(MergeTexts.button == "Merge")
        #expect(MergeTexts.label(.squash) == "Squash and merge")
        #expect(MergeTexts.label(.merge) == "Create a merge commit")
        #expect(MergeTexts.label(.rebase) == "Rebase and merge")
        #expect(
            MergeTexts.confirm(.squash, pr: pr, base: "main")
                == ConfirmText(
                    title: "Squash and merge Owner-A/Repo-A#7 into main?", body: "",
                    confirm: "Merge"))
        #expect(
            MergeTexts.confirm(.merge, pr: pr, base: "release/1.0").title
                == "Merge commit Owner-A/Repo-A#7 into release/1.0?")
        #expect(
            MergeTexts.confirm(.rebase, pr: pr, base: "main").title
                == "Rebase and merge Owner-A/Repo-A#7 into main?")
        #expect(
            MergeTexts.confirm(.squash, pr: pr, base: "ma\u{200B}in\u{202E}").title
                == "Squash and merge Owner-A/Repo-A#7 into main?")
        // What the row says about its checks goes under the question.
        #expect(
            MergeTexts.confirm(.squash, pr: pr, base: "main", note: "2 of 5 checks.").body
                == "2 of 5 checks.")
        #expect(
            MergeTexts.mergedEvent(pr, base: "ma\u{2066}in")
                == "Reviews: Merged Owner-A/Repo-A#7 into main.")
        #expect(
            MergeRefusal.notReady.message
                == "This pull request isn't ready to merge any more.")
        #expect(MergeRefusal.updating.message == MergeTexts.updating)
        // GitHub's refusal shows in the app's plain error text, with GitHub's own reason.
        let moved = "Head branch was modified. Review and try the merge again."
        #expect(
            MergeRefusal.failed(.refused(moved)).message
                == "GitHub refused the request: \(moved)")
        #expect(MergeRefusal.failed(.timedOut).message == GitHubError.timedOut.message)
    }

    // After the dialog, the row of now must still merge the same head into the same base with the
    // chosen method. A new head, a retargeted base or a method the repository no longer allows
    // stops it.
    @Test func theRowOfNowMustStillOfferTheConfirmedMerge() throws {
        let shown = try offer(.squash, [.merge, .squash])
        #expect(shown.matches(shown, method: .merge))
        var moved = shown
        moved.head = try R.commit("c")
        #expect(!moved.matches(shown, method: .squash))
        var retargeted = shown
        retargeted.base = "release/1.0"
        #expect(!retargeted.matches(shown, method: .squash))
        var narrowed = shown
        narrowed.methods = [.squash]
        #expect(!narrowed.matches(shown, method: .merge))
        #expect(narrowed.matches(shown, method: .squash))
    }

    // The fresh read gives the PR as GitHub has it now. An answer with errors, or with no ID, no
    // known state, no draft flag, no head, no base or no allowed flags, is a bad answer, so
    // nothing goes. A merge status Bifrost doesn't know reads as none.
    @Test func theFreshReadOfThePR() throws {
        #expect(
            try fresh(answer())
                == FreshMerge(
                    id: try R.node("PR_1"), state: .open, isDraft: false, head: try R.commit("a"),
                    base: "main", status: .clean, allowed: [.merge, .squash]))
        #expect(try fresh(answer { _, pr in pr["mergeStateStatus"] = "SOMETIMES" }).status == nil)
        let errors = ReviewData.json(["errors": [["message": "Could not resolve to a node."]]])
        #expect(FreshMerge.decode(errors) == .failure(.refused("Could not resolve to a node.")))
        let broken: [Edit] = [
            { _, pr in pr["id"] = nil }, { _, pr in pr["state"] = "GONE" },
            { _, pr in pr["isDraft"] = .null }, { _, pr in pr["headRefOid"] = "abc" },
            { _, pr in pr["baseRefName"] = 3 },
            { repository, _ in repository["squashMergeAllowed"] = nil },
        ]
        for edit in broken {
            #expect(FreshMerge.decode(answer(edit)) == .failure(.badAnswer))
        }
    }

    // The write goes only when the fresh read still shows what the user confirmed: the PR open,
    // not a draft, CLEAN, on the head and base the dialog named, with the method still allowed. It
    // merges the PR with the ID GitHub gave and the head the row showed.
    @Test func theWriteNeedsTheFreshReadToShowTheConfirmedMerge() throws {
        let shown = try offer(.squash, [.merge, .squash])
        let click = UserClick()
        let now = try fresh(answer())
        #expect(
            MergeRule.write(now, confirmed: shown, method: .squash, click: click)
                == .mergePR(
                    pr: try R.node("PR_1"), head: try R.commit("a"), method: .squash,
                    click: click))
        #expect(
            MergeRule.write(now, confirmed: shown, method: .merge, click: click)?.mutation
                == "mergePullRequest")
        let edits: [Edit] = [
            { _, pr in pr["state"] = "MERGED" }, { _, pr in pr["state"] = "CLOSED" },
            { _, pr in pr["isDraft"] = true }, { _, pr in pr["mergeStateStatus"] = "BLOCKED" },
            { _, pr in pr["mergeStateStatus"] = "UNKNOWN" },
            { _, pr in pr["mergeStateStatus"] = "BEHIND" },
            { _, pr in pr["mergeStateStatus"] = "UNSTABLE" },
            { _, pr in pr["headRefOid"] = .string(String(repeating: "c", count: 40)) },
            { _, pr in pr["baseRefName"] = "release/1.0" },
            { repository, _ in repository["squashMergeAllowed"] = false },
        ]
        for edit in edits {
            let then = try fresh(answer(edit))
            #expect(MergeRule.write(then, confirmed: shown, method: .squash, click: click) == nil)
        }
        // A method the row didn't offer never goes, even when GitHub allows it now.
        let rebase = try fresh(answer { repository, _ in repository["rebaseMergeAllowed"] = true })
        #expect(MergeRule.write(rebase, confirmed: shown, method: .rebase, click: click) == nil)
    }

    // A round, a queued round or writes of Bifrost's own that wait in the state (an outbox, an
    // Apply's or an own request's) keep the merge from going.
    @Test func ownWorkInTheStateKeepsTheMergeBack() throws {
        let pr = try R.key("owner-a/repo-a#1")
        var state = R.turnedOn()
        #expect(!MergeRule.ownWorkWaits(pr, in: state))
        state.prs[pr] = PRState()
        #expect(!MergeRule.ownWorkWaits(pr, in: state))
        state.queue = [QueueEntry(pr: pr, kind: .request, at: R.at(-1))]
        #expect(MergeRule.ownWorkWaits(pr, in: state))
        state.queue = []
        state.prs[pr]?.round = ActiveRound(
            phase: .preparing, startedAt: R.at(-1), at: R.at(-1), kind: .ci)
        #expect(MergeRule.ownWorkWaits(pr, in: state))
        state.prs[pr]?.round = nil
        let head = try R.commit("a")
        state.prs[pr]?.outbox = Outbox(
            headSHA: head, mergeBase: head, startedAt: R.at(-10), seen: [:],
            posts: [OutboxPost(id: "rerequest", state: .todo, write: .rerequest(logins: nil))])
        #expect(MergeRule.ownWorkWaits(pr, in: state))
    }
}
