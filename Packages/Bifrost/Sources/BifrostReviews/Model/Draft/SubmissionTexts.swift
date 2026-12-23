// What a submission says about itself (docs/behaviour/reviews.md, "A submission"): how much of it
// is on GitHub, why it stands still, and what's in it. The sheet, the pull request's row and the
// button take their words from here, so they never say two things.
import BifrostFoundation
import BifrostSessions
import Foundation

extension SubmissionCount {
    // "3 sent · 1 not confirmed · 2 not sent"
    package var text: String {
        [
            sent > 0 ? "\(sent) sent" : nil, notConfirmed ? "1 not confirmed" : nil,
            notSent > 0 ? "\(notSent) not sent" : nil,
        ].compactMap { $0 }.joined(separator: " · ")
    }
}

extension Submission.Operation {
    // What it is, for its row.
    package var title: String {
        switch content {
        case .push: "Push fixes"
        case .reply: "Reply"
        case .resolve: "Resolve conversation"
        case .review(let review):
            switch review.verdict {
            case .approve: "Approve"
            case .comment: "Comment"
            case .requestChanges: "Request changes"
            }
        case .request: "Request review"
        case nil: "Something only a newer Bifrost can send"
        }
    }

    // The words that go, one text for each.
    package var texts: [String] {
        switch content {
        case .reply(let reply): [reply.text]
        case .review(let review):
            ([review.body] + review.comments.map(\.placed)).filter { !$0.trimmed().isEmpty }
        case .request(let people): [people.map(\.login).joined(separator: ", ")]
        case .push(let push): [push.message]
        case .resolve, nil: []
        }
    }
}

extension DraftComment {
    // The comment under the place it goes to. A line of the old side has a number of its own, so it
    // says so.
    var placed: String {
        let side = side == .left ? "old " : ""
        let lines =
            startLine.flatMap { $0 == line ? nil : "lines \($0) to \(line)" } ?? "line \(line)"
        return "\(path) \(side)\(lines)\n\(body)"
    }
}

extension SubmissionProblem {
    package var message: String {
        switch self {
        case .nothingToSend: "Nothing to submit."
        case .noDecision: "Choose Comment, Approve or Request changes."
        case .needsSummary: "Request changes needs a summary."
        case .blank: "A comment or reply is empty."
        case .tooLong(nil): "The summary is too long for GitHub."
        case .tooLong: "A comment or reply is too long for GitHub."
        case .ownPR: "You can only comment on your own pull request."
        case .notPlaced(let ids): Self.comments(ids, "on lines that have changed")
        case .notInDiff(let ids): Self.comments(ids, "on lines GitHub doesn't take comments on")
        case .twoReplies: "A conversation has two replies. Put them in one."
        case .notLooked: Self.otherChanges
        case .unread: "Part of this draft needs a newer version of Bifrost, so it can't approve."
        case .fixesNotReady: "Preparing the fixes\u{2026}"
        case .mayHold(let hit): ProposalTexts.checkFirst(hit)
        case .fixNotIncluded:
            "A reply is about a fix that isn't included. Include the fix, or change the reply."
        }
    }

    private static func comments(_ ids: [UUID], _ what: String) -> String {
        ids.count == 1 ? "1 comment is \(what)." : "\(ids.count) comments are \(what)."
    }
}

extension FixProblem {
    package var message: String {
        switch self {
        case .gone: "A fix in this draft is no longer available. Remove it to submit the rest."
        case .changed(_, let name): "\(Self.quoted(name)) has changed. Review it before you submit."
        case .doesNotFit(_, let name):
            "\(Self.quoted(name)) doesn't apply on top of the other changes. Remove it to submit "
                + "the rest."
        case .notRead:
            "Bifrost couldn't read the fixes from its copy of the repository. Try again in a "
                + "moment."
        case .notNow(let reason): ProposalTexts.notNow(reason)
        }
    }

    // The first line of its commit message.
    static func quoted(_ name: String) -> String {
        "\u{201c}\(withoutHiddenCharacters(name))\u{201d}"
    }
}

extension PushRefusal {
    // The same as message, for a submission: nothing else of it has gone, and it's a click of
    // yours that sends it again.
    package var inSubmission: String {
        let unsigned = "Turn off Sign commits through GitHub to push them."
        return switch self {
        case .target: "Bifrost can't push to this branch."
        case .fork: "This pull request comes from a fork, where Bifrost can't push."
        case .rewritten, .moved, .conflict:
            "Someone pushed to this branch. Review the new commits before you submit."
        case .deleted(madeAgain: false): "This branch was deleted on GitHub."
        case .deleted(madeAgain: true): message
        case .tooLarge:
            "The fixes are over 4 MB, which is too large for a commit GitHub signs. \(unsigned)"
        case .fileMode:
            "The fixes change a link or an executable file, which GitHub can't keep in a commit "
                + "it signs. \(unsigned)"
        case .refused:
            "GitHub refused the push. The branch may be protected. The Event log has the reason."
        case .workflowScope: ProposalTexts.noWorkflowScope
        case .git: "Bifrost couldn't push the fixes. The Event log has the details."
        case .unknown: SubmissionStop.notConfirmed.message
        }
    }
}

extension SubmissionHold {
    package var message: String {
        switch self {
        case .otherPR: "GitHub's answer was about another pull request. Try again."
        case .otherAccount: "GitHub CLI is signed in to another account."
        case .closed: "This pull request is closed or merged."
        case .ownPR: SubmissionProblem.ownPR.message
        case .notYours: "You can only do this on your own pull request."
        case .notShown: "GitHub doesn't show the new commit yet. Try again in a moment."
        case .pendingReview:
            "You have a pending review on GitHub. Submit or delete it there first."
        case .newCommit(let commit): "New commit \(commit.short). Move your draft to submit it."
        case .targetChanged(let target):
            "The target changed to \(withoutHiddenCharacters(target)). Review the changes, then "
                + "choose Approve again."
        case .targetRewritten:
            "The target branch was rewritten. Review the changes, then choose Approve again."
        case .targetMoved:
            "The target branch changed while Bifrost was checking it. Choose Approve again."
        case .basesChanged: "The changes in this pull request are different now. Review them again."
        case .targetNotKnown: "Bifrost couldn't check the target branch. Try again."
        case .severalBases:
            "This branch and its target have more than one common starting point, so it can't be "
                + "approved here."
        case .notLooked: "Review the changes, then choose Approve again."
        case .otherReview(nil): "Bifrost couldn't read your reviews on GitHub. Try again."
        case .otherReview: "You've submitted another review since. Check it on GitHub first."
        case .conversation(_, .resolved): "This conversation was resolved after you wrote this."
        case .conversation(_, .newComment): "There's a new comment in this conversation."
        case .conversation(_, .gone): "This conversation was deleted."
        case .conversation(_, .notKnown), .conversation(_, .open):
            "Bifrost couldn't read all of this conversation. Reply on GitHub instead."
        case .approval(let refusal): refusal.message
        case .nobodyToAsk:
            "Nobody here can be asked for another review any more, so no request was sent."
        }
    }
}

extension SubmissionStop {
    package var message: String {
        switch self {
        case .switchedOff: "Submitting is off in this version."
        case .fixesOff:
            "Pushing fixes is off in this version. Remove the fix from your draft to submit "
                + "the rest."
        case .busy: "Another review of this pull request is being sent. Try again in a moment."
        case .alreadyOpen: "Part of an earlier submission hasn't been sent."
        case .shut(let shut): shut.message
        case .notSaved: "Bifrost couldn't save its progress, so nothing more was sent."
        case .readFailed(let error): error.message
        case .held(let hold): hold.message
        case .refused(let words), .fixes(let words): words
        case .mayBeThere:
            "You have a new comment or review there that looks different. Check it before you send "
                + "this again."
        case .cannotTell: "Bifrost can't tell whether this is on GitHub already. Check it there."
        case .notConfirmed: "GitHub didn't confirm this. Check again before you send it."
        case .notThere: "This isn't on GitHub. You can send it again."
        case .hidden:
            "This reply is in your pending review on GitHub. Others can't see it until you submit "
                + "that review."
        case .differs: "What's on GitHub is different from what you sent."
        case .unreadable: "This submission needs a newer version of Bifrost."
        }
    }
}
