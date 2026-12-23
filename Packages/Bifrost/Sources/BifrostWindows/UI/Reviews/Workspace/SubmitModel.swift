// What the submission sheet shows and does (docs/behaviour/reviews.md, "A submission"), apart from
// how it looks. Before the click it's the list the draft makes, and after it the same list with
// what became of each. Every rule is in the list and in Submitter.
import BifrostFoundation
import BifrostReviews
import BifrostSessions
import Foundation
import Observation

// The pull request as the window has it when the sheet opens.
package struct SubmitFacts {
    package var now: PRNow
    // The merge bases of the comparison on the screen, or none without one.
    package var mergeBases: [CommitID]
    package var account: String
    package var isOwn: Bool
    // Your finished reviews on it, without the ones that only hold replies.
    package var known: [String]
    // The people you could ask to look again (OutboxRules.reviewersToOffer).
    package var reviewers: [AskedReviewer]
    // Every comment that was on the screen, with when it last changed.
    package var comments: [NodeID: Date]
    // Whether GitHub takes a comment on those lines.
    package var shows: (DraftComment) -> Bool

    package init(
        now: PRNow, mergeBases: [CommitID], account: String, isOwn: Bool, known: [String],
        reviewers: [AskedReviewer] = [], comments: [NodeID: Date] = [:],
        shows: @escaping (DraftComment) -> Bool
    ) {
        self.now = now
        self.mergeBases = mergeBases
        self.account = account
        self.isOwn = isOwn
        self.known = known
        self.reviewers = reviewers
        self.comments = comments
        self.shows = shows
    }
}

@MainActor
@Observable
package final class SubmitModel {
    package enum Choice: Sendable, CaseIterable {
        case comment, approve, requestChanges
    }

    // What the one button does.
    package enum Action: Sendable, Equatable {
        case submit, postRemaining, checkAgain
    }

    package let pr: PRKey
    package var facts: SubmitFacts
    // The comparison that's on the screen, or nil. When it goes, so does the choice to approve.
    // Only opening one more of its files changes nothing about that.
    package var look: ComparisonShown? {
        didSet { if look?.bases != oldValue?.bases, picked == .approve { picked = nil } }
    }
    private var picked: Choice?
    // Where only comments can go, nobody has to choose that.
    package var choice: Choice? { picked ?? (facts.isOwn || onlyComments ? .comment : nil) }
    // Only in the trial build (docs/behaviour/shell.md): its filter refuses the other two, and by
    // then your replies would be out already.
    package var onlyComments = false
    // The fixes of the draft as one commit, or why there's none. nil while Bifrost works on it.
    private var fixes: Result<MadeFixes, FixProblem>?
    @ObservationIgnored private let submitter: Submitter
    @ObservationIgnored private let files: ReviewFiles

    package init(
        pr: PRKey, facts: SubmitFacts, look: ComparisonShown?, submitter: Submitter,
        files: ReviewFiles
    ) {
        self.pr = pr
        self.facts = facts
        self.look = look
        self.submitter = submitter
        self.files = files
    }

    // MARK: - Before the click

    package func canChoose(_ choice: Choice) -> Bool {
        if onlyComments, choice != .comment { return false }
        if step != nil || open != nil && (choice != .approve || !needsApproval) { return false }
        return switch choice {
        case .comment: true
        case .requestChanges: !facts.isOwn
        case .approve: !facts.isOwn && look != nil
        }
    }

    // What's left has an approval in it. After a restart or with another comparison on the screen
    // nobody has chosen that one, so it doesn't go until you do.
    package var needsApproval: Bool { step == nil && open?.waitsForApproval == true }

    // Why Approve and Request changes are off. On your own pull request they always are.
    package var whyOff: String? {
        onlyComments && !facts.isOwn ? "Off in this build. Approve on GitHub for now." : nil
    }

    // The files that nobody could see, for beside Approve. They don't stop it.
    package var notRead: String? {
        guard !onlyComments, let paths = look?.notRead, !paths.isEmpty else { return nil }
        let names = paths.prefix(3).map(withoutHiddenCharacters).joined(separator: ", ")
        let more = paths.count > 3 ? " and \(paths.count - 3) more" : ""
        return "Not shown, as Git took too long: \(names)\(more)"
    }

    package func choose(_ new: Choice) { if canChoose(new) { picked = new } }

    package var summary: String {
        get { files[pr].draft.summary }
        // Emptied in one go, it gives back the agent's findings that were in it.
        set { if !isLocked { files.type(pr) { $0.changeDraft { $0.summary = newValue } } } }
    }

    // While something of it is on its way or left, the texts stay as they are.
    package var isLocked: Bool { step != nil || open != nil }

    // There's something new to look at once a fix goes, and only you ask on your own.
    package var reviewers: [AskedReviewer] {
        facts.isOwn && !files[pr].draft.fixes.isEmpty ? facts.reviewers : []
    }

    // Everybody's ticked until you say so, and that's kept when you close the sheet.
    package func asks(_ reviewer: AskedReviewer) -> Bool {
        files.unasked[pr]?.contains(reviewer) != true
    }

    package func ask(_ reviewer: AskedReviewer, _ isAsked: Bool) {
        if isLocked { return }
        if isAsked {
            files.unasked[pr]?.remove(reviewer)
        } else {
            files.unasked[pr, default: []].insert(reviewer)
        }
    }

    // The fixes and the head they go on. With other ones they have to be put together again.
    package var toPrepare: [String] {
        let fixes = files[pr].draft.fixes
        return fixes.isEmpty ? [] : [facts.now.head.hex] + fixes.map { $0.id.text + $0.commit.hex }
    }

    // Put the fixes of the draft together, so the sheet shows the commit that goes.
    package func prepare() async {
        let asked = toPrepare
        fixes = nil
        if asked.isEmpty || isLocked { return }
        let made = await submitter.putTogether(
            files[pr].draft.fixes, on: facts.now.head, of: pr)
        if asked == toPrepare { fixes = made }
    }

    private var decision: SubmissionDecision? {
        switch choice {
        case .comment: .comment
        case .requestChanges: .requestChanges
        case .approve: look.map(SubmissionDecision.approve)
        case nil: nil
        }
    }

    // The list the draft makes now, or why it can't go.
    private var made: Result<Submission, SubmissionProblem> {
        Submission.list(
            files[pr].draft, decision, on: facts.now, mergeBases: facts.mergeBases,
            account: facts.account, isOwn: facts.isOwn, known: facts.known,
            fixes: try? fixes?.get(), request: reviewers.filter(asks), at: .now,
            shows: facts.shows)
    }

    // The list that still has something left, or that's all there.
    private var open: Submission? {
        guard let list = files[pr].submission, list.isOpen else { return nil }
        return list
    }

    // MARK: - What it shows

    package var step: SubmissionStep? { submitter.steps[pr] }
    package var isWaiting: Bool { step == .waiting }
    package var stop: SubmissionStop? { submitter.stop(pr) }

    package var operations: [Submission.Operation] {
        open?.operations ?? (try? made.get().operations) ?? []
    }

    // The fixes of the push, each with its name and files, in the order they go on the branch. They
    // show while the list can't go yet too, as something in them may need a look first.
    package var changes: [SentFix] {
        if let open { return open.operations.lazy.compactMap(\.push).first?.fixes ?? [] }
        return (try? fixes?.get())?.push.fixes ?? []
    }

    // "3 sent · 1 not confirmed · 2 not sent" once some of it is out.
    package var heading: String {
        if let count = files[pr].submissionCount, count.sent > 0 || count.notConfirmed {
            return count.text
        }
        return isSubmitted ? "Submitted" : facts.isOwn ? "Submit comments" : "Submit review"
    }

    // All of it is there, and nothing new is waiting.
    package var isSubmitted: Bool {
        open == nil && operations.isEmpty && files[pr].submission != nil
    }

    // There's something to say, and it isn't said yet whether it approves or asks for changes.
    package var needsDecision: Bool {
        if open == nil, step == nil, case .failure(.noDecision) = made { true } else { false }
    }

    // The one line under it: what it's doing, or why it isn't.
    package var status: String? {
        switch step {
        case .waiting: return "Waiting for updates to finish"
        case .checking: return "Checking\u{2026}"
        case .sending: return "Sending\u{2026}"
        case nil: break
        }
        if let stop { return stop.message }
        guard open == nil, case .failure(let problem) = made else { return nil }
        if problem == .fixesNotReady, case .failure(let why)? = fixes { return why.message }
        return problem.message
    }

    // The conversation a stop is about, whose newest comment you may not have seen.
    package var question: PRComment? { submitter.conversations[pr]?.comments.last }

    package var action: Action {
        guard let open else { return .submit }
        return switch open.next {
        case .notSent, .done: .postRemaining
        case .inDoubt, .differs, .unreadable: .checkAgain
        }
    }

    // It names what it does and, for an approval, the commit and the branch it's for.
    package var button: String {
        // An approval never goes with a push, as nobody approves their own.
        let pushes = action == .submit && operations.contains { $0.push != nil }
        guard pushes else { return answer }
        let rest = operations.contains { $0.push == nil }
        return rest ? "Push fixes and submit" : "Push fixes"
    }

    private var answer: String {
        let approves = choice == .approve
        switch action {
        case .postRemaining where !(approves && needsApproval): return "Post remaining"
        case .checkAgain: return "Check again"
        case .submit, .postRemaining: break
        }
        switch choice {
        case .approve:
            return "Approve \((open?.commit ?? facts.now.head).short) for "
                + withoutHiddenCharacters(open?.target ?? facts.now.target)
        case .requestChanges: return "Request changes"
        case .comment: return "Submit comments"
        case nil: return "Post replies"
        }
    }

    package var canAct: Bool {
        if step != nil { return false }
        // A review that came back different has nothing more to look for.
        if case .differs(let operation)? = open?.next, operation.githubID != nil { return false }
        if action != .submit { return true }
        if case .success = made { return true }
        return false
    }

    // Why the button is off, to read beside it. It's on only while this is nil, so it's never grey
    // without a word. wait: why nothing can be approved now, which only the page knows.
    package func whyNot(_ wait: String?) -> String? {
        if canAct {
            let approves = choice == .approve && action != .checkAgain
            return approves && (!isLocked || needsApproval) ? wait : nil
        }
        if needsDecision, wait != nil || !canChoose(.approve) {
            return "Choose Comment or Request changes."
        }
        // What's left is something GitHub has differently, and a restart forgets the stop itself.
        return status ?? SubmissionStop.differs.message
    }

    // MARK: - The clicks

    package func act(click: UserClick) async {
        // Only for an approval that's chosen now.
        let look = choice == .approve ? look : nil
        switch action {
        case .checkAgain: await submitter.check(pr)
        case .postRemaining:
            await submitter.postRemaining(pr, shown: facts.comments, look: look, click: click)
        case .submit:
            guard case .success(let list) = made else { return }
            await submitter.submit(list, for: pr, shown: facts.comments, look: look, click: click)
        }
        // With all of it there, the next one starts without a choice.
        if step == nil, stop == nil, open == nil, files[pr].submission != nil {
            picked = nil
            files.unasked[pr] = nil
        }
    }

    // Cancel, or the sheet closed. A click that still waits for its turn is taken back, and one
    // that's further goes on.
    package func stopWaiting() { submitter.stopWaiting(pr) }

    // What you can do about a stop, beside the button.
    package enum Remedy: Sendable, Hashable {
        // Send yours although you've been shown something new.
        case keep
        case takeOut, putBack, isThere, isNotThere
        // The fixes may hold something that shouldn't get out, and you've looked.
        case accept

        package var title: String {
            switch self {
            case .keep: "Keep reply"
            case .takeOut: "Remove"
            case .putBack: "Move back to draft"
            case .isThere: "On GitHub"
            case .isNotThere: "Not on GitHub"
            case .accept: "Include despite the warning"
            }
        }
    }

    package var remedies: [Remedy] {
        guard step == nil else { return [] }
        var remedies: [Remedy] = []
        switch stop {
        case .held(.conversation(_, .resolved)), .held(.conversation(_, .newComment)):
            remedies.append(.keep)
        case .differs: remedies.append(.isThere)
        default: break
        }
        guard let open else {
            if case .failure(.mayHold) = made { remedies.append(.accept) }
            return remedies
        }
        switch open.next {
        case .differs(let operation):
            if operation.githubID == nil, operation.review == nil { remedies.append(.isNotThere) }
        // The replies after a push can say that something's fixed, so it only goes with them.
        case .notSent(let next): remedies += next.push == nil ? [.takeOut, .putBack] : [.putBack]
        case .done, .inDoubt, .unreadable: break
        }
        return remedies
    }

    package func run(_ remedy: Remedy, click: UserClick) {
        switch (remedy, open?.next) {
        case (.keep, _): submitter.keep(pr)
        case (.accept, _):
            guard case .success(var made)? = fixes else { return }
            made.isAccepted = true
            fixes = .success(made)
        case (.putBack, _): submitter.putBack(pr)
        case (.takeOut, .notSent(let next)?): submitter.takeOut(pr, next.id)
        case (.isThere, .differs(let next)?): submitter.isThere(pr, next.id, click: click)
        case (.isNotThere, .differs(let next)?): submitter.isNotThere(pr, next.id, click: click)
        case (.takeOut, _), (.isThere, _), (.isNotThere, _): break
        }
    }
}
