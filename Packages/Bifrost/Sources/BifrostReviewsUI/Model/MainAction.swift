// The one main button of the review window: what's next for the pull request that's open
// (docs/behaviour/review-window.md, "The main button"). It's the first that applies, and it stops
// at the first thing nobody knows yet, so the button never turns into another one under your
// pointer. ReviewPage+Bar collects the facts and does what a press asks.
import BifrostFoundation
import BifrostReviews
import Foundation

struct MainAction: Equatable {
    enum Press: Equatable {
        case go(ReviewGoal)
        case agent(AgentAction)
        // Look something up about your draft pull request again (ReadyForReview). What goes to
        // GitHub has a sheet, so nothing in here writes by itself.
        case checkAgain, readAgain
    }

    // Yours is blue. The agent's is purple, with its icon on one that starts it.
    enum Look: Equatable { case yours, agents, startsAgent }

    // Your own draft pull request, and how far reading it is.
    enum Ready: Equatable {
        case loading
        // Nobody knows who'd be asked. isReading: you've pressed for another try.
        case unread(String?, isReading: Bool)
        // One that was sent and may have worked can only be looked up. The same with isChecking.
        case inDoubt(String?, isChecking: Bool)
        case offered(String?, isRunning: Bool)
    }

    struct Facts {
        var isOwn = false
        // Not merged or closed.
        var isOpen = true
        // "2 sent, 1 not confirmed", while a submission isn't finished.
        var sending: String?
        var inDraft = 0
        // Why the sheet can't be opened, or else its button in full, with the key.
        var submitHold: String?
        var submitTip: String?
        var isInFiles = false
        // GitHub has said how it is now, or that couldn't be read.
        var isRead = false
        // nil: merging isn't what's next.
        var merge: MergeWay?

        // For somebody else's. You've viewed a file of it, or reviewed it before.
        var hasStarted = false
        var hasReview = false
        // nil: the files aren't here yet.
        var isAllViewed: Bool?

        // For your own. nil: it's not a draft, or it can't be made ready here.
        var ready: Ready?
        // A resolved merge waits, and its page is up.
        var hasMerge = false
        var isMergeOpen = false
        var canResolve = false
        var canUpdate = false
        var updateNote: String?
        var canAsk = false
    }

    var text: String
    var press: Press
    // How many comments are in your draft.
    var count = 0
    var look = Look.yours
    var isOn = true
    // Why it's off, or what else there is to know about it.
    var tip: String?

    // nil: there's nothing to do next, or nobody knows yet what it is.
    static func next(_ facts: Facts) -> MainAction? {
        if let sending = facts.sending { return submit(sending, count: 0, facts) }
        return facts.isOwn ? own(facts) : others(facts)
    }

    // What only this button does, for More while your draft or Files has taken its place.
    static func others(than main: MainAction?, _ facts: Facts) -> [MainAction] {
        let ready = facts.isOwn ? facts.ready : nil
        let merge = ready == nil ? facts.merge.map { merge($0, facts) } : nil
        return [ready.map(makeReady), merge].compactMap(\.self).filter {
            $0.isOn && $0.press != main?.press && $0.press != .go(.github)
        }
    }

    private static func others(_ facts: Facts) -> MainAction? {
        if let way = facts.merge, facts.inDraft == 0, !facts.isInFiles { return merge(way, facts) }
        if facts.isInFiles || facts.inDraft > 0 || facts.isAllViewed == true {
            return submit("Submit review", count: facts.inDraft, facts)
        }
        guard facts.isOpen else { return nil }
        let goal: ReviewGoal = facts.hasReview ? .sinceReview : .review
        // Without a file you've viewed there's one left, whatever the files are.
        guard facts.hasStarted else { return MainAction(text: "Review", press: .go(goal)) }
        return MainAction(text: "Continue review", press: .go(goal))
            .off(if: facts.isAllViewed == nil)
    }

    private static func own(_ facts: Facts) -> MainAction? {
        if facts.inDraft > 0 { return submit("Submit comments", count: facts.inDraft, facts) }
        if let ready = facts.ready { return makeReady(ready) }
        if facts.hasMerge {
            guard !facts.isMergeOpen else { return nil }
            return MainAction(text: "View merge", press: .go(.merge), look: .agents)
        }
        if facts.canResolve {
            return MainAction(
                text: AgentText.resolveConflicts, press: .agent(.item(.resolveNow)),
                look: .startsAgent)
        }
        if let way = facts.merge { return merge(way, facts) }
        guard facts.isRead else { return nil }
        if facts.canUpdate {
            return MainAction(
                text: "Update branch", press: .go(.updateBranch), tip: facts.updateNote)
        }
        return facts.canAsk ? MainAction(text: "Request review", press: .go(.requestReview)) : nil
    }

    private static func submit(_ text: String, count: Int, _ facts: Facts) -> MainAction {
        MainAction(
            text: text, press: .go(.submit), count: count, isOn: facts.submitHold == nil,
            tip: facts.submitHold ?? facts.submitTip)
    }

    // Whether there's a merge queue is only known once it's read, and that's another button.
    private static func merge(_ way: MergeWay, _ facts: Facts) -> MainAction {
        MainAction(text: way.button, press: .go(way.goal), tip: way.note)
            .off(if: way.goal == .mergePR && !facts.isRead)
    }

    private static func makeReady(_ ready: Ready) -> MainAction {
        switch ready {
        case .loading: MainAction(text: ReadyText.make, press: .go(.makeReady)).off(if: true)
        case .unread(let why, let isReading):
            MainAction(text: ReadyText.readAgain, press: .readAgain, tip: why).off(if: isReading)
        case .inDoubt(let note, let isChecking):
            MainAction(text: ReadyText.checkAgain, press: .checkAgain, tip: note)
                .off(if: isChecking)
        case .offered(let note, let isRunning):
            MainAction(
                text: ReadyText.make, press: .go(.makeReady), isOn: !isRunning, tip: note)
        }
    }

    private func off(if isLoading: Bool) -> MainAction {
        guard isLoading else { return self }
        var action = self
        (action.isOn, action.tip) = (false, "Loading")
        return action
    }
}

// The words about a draft pull request.
enum ReadyText {
    static let make = "Ready for review"
    static let checkAgain = "Check draft status"
    static let readAgain = "Reload reviewers"
    static let unread = "Couldn\u{2019}t load who\u{2019}s asked to review"

    // Who the sheet names. nil: GitHub didn't tell all of them.
    static func reviewers(_ people: [String]?) -> String {
        guard let people else { return "Names unavailable" }
        return people.isEmpty ? "None" : names(people)
    }

    // GitHub asks the code owners by itself at that moment, and doesn't say beforehand who they
    // are.
    static func asks(_ people: [String]?) -> String {
        guard let people else {
            return "Requests a review from the reviewers and code owners. Names unavailable."
        }
        if people.isEmpty { return "No reviewers. GitHub asks any code owners." }
        return "Asks \(names(people)) to review, and any code owners"
    }

    private static func names(_ people: [String]) -> String {
        people.map(withoutHiddenCharacters).formatted(
            .list(type: .and).locale(Locale(identifier: "en_GB")))
    }
}
