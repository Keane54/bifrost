// What the agent is up to on the open pull request, for the button in the bar and the strip in
// Overview (docs/behaviour/review-window.md, "Huginn's work"). What's on offer comes from the
// menu of the Reviews panel (ReviewsMenu), so the two never differ, and the words are all in
// AgentText.
import BifrostReviews
import Foundation

// What the services know about it. A window without an agent has none of this.
package struct AgentFacts: Sendable, Equatable {
    package enum Session: Sendable, Equatable { case open, needsYou }

    // As the Reviews panel has it. nil: it's in none of your lists.
    package var row: ReviewRow?
    // Its session, while there is one to open.
    package var session: Session?
    // When the round that runs now began.
    package var since: Date?
    // That round only updates the findings.
    package var isUpdating = false
    // The findings can be asked for again.
    package var update: FindingsUpdate?
    // How many others of the same kind are running.
    package var others = 0
    // Something else on this pull request has to finish first.
    package var isHeldUp = false
    // A resolved merge goes without you having seen it.
    package var pushesMerges = false

    package init(row: ReviewRow? = nil, session: Session? = nil, since: Date? = nil) {
        self.row = row
        self.session = session
        self.since = since
    }
}

package enum AgentAction: Hashable, Sendable {
    // One of the Reviews panel's menu.
    case item(ReviewsMenuItem)
    // What the window shows itself.
    case findings, fixes, replies, ticketEdits, merge
    // The sheet that applies all of those together.
    case applyAll
    // Opens the trust step of the repository.
    case trust

    // It starts or stops an agent, which not every build can.
    var isCommand: Bool {
        guard case .item(let item) = self else { return false }
        return item != .openSession && item != .answerClaude
    }
}

package struct AgentWork: Sendable, Equatable {
    package enum Icon: Sendable, Equatable {
        case agent, waiting, running, needsYou, failed, commit, fix, reply, edit, conflict, merge
    }

    // What Overview doesn't have to say again. That the agent waits for you or couldn't finish is
    // always said here.
    package enum Said: Sendable, Hashable {
        case findings, fixes, replies, ticketEdits, conflicts, merge
    }

    // What the agent has ready for you to look at.
    package struct Ready: Sendable, Equatable {
        package var fixes = 0
        package var replies = 0
        package var ticketEdits = 0

        var all: Int { fixes + replies + ticketEdits }
        var isOneKind: Bool { all == max(fixes, replies, ticketEdits) }
        var actions: [AgentAction] {
            (fixes > 0 ? [.fixes] : []) + (replies > 0 ? [.replies] : [])
                + (ticketEdits > 0 ? [.ticketEdits] : [])
        }
        var says: Set<Said> {
            Set(
                (fixes > 0 ? [.fixes] : []) + (replies > 0 ? [.replies] : [])
                    + (ticketEdits > 0 ? [.ticketEdits] : []))
        }
        var icon: Icon { fixes > 0 ? .fix : replies > 0 ? .reply : .edit }
    }

    // What the names of the buttons depend on.
    package struct Naming: Sendable, Equatable {
        package var isYours = false
        // There's been a review already.
        package var isAgain = false
        package var ready = Ready()
        // How many can go in one go.
        package var applyAll = 0
        package var isWorking = false
        // Your own has comments for the agent.
        package var hasComments = false
    }

    // What the page knows besides.
    package struct Known {
        package var facts = AgentFacts()
        package var run: ReviewRun?
        // The findings you haven't done anything with.
        package var findings = 0
        package var head: CommitID?
        // What came after the commit the agent looked at. nil: that isn't known.
        package var newCommits: Int?
        // "Conflicts with main".
        package var conflicts: String?
        package var now: Date
        // How many of what's ready can go together. 0: there's no Apply all.
        package var applyAll = 0
        // What the agent asks can be answered here, and the question when it's the only one.
        package var canAnswer = false
        package var question: String?
        // Whether there's a main window to open the session and the log in.
        package var canOpenSession = false
        // The same for the trust step.
        package var canTrust = false
        package var readsOnly = false

        package init(now: Date) { self.now = now }
    }

    package var icon: Icon
    package var title: String
    package var line: String?
    // Why the last round failed or why another can't start, when the line already says something
    // else.
    package var trouble: String?
    // In the bar, and what's left of that when there's no room for the words.
    package var label: String
    package var short: String?
    // Nothing has happened that you'd have to know about.
    package var isQuiet = false
    // The strip's buttons, and the first is what a click on the one in the bar does. With isMenu
    // that opens the menu, as its label says how it stands and not what the click would do.
    package var buttons: [AgentAction] = []
    package var isMenu = false
    // What the agent can do, and then its session. It's the same list every time, so you know where
    // to look, and grey is what there's nothing to do for now. What it has ready is in Overview.
    package private(set) var menu: [[AgentAction]] = []
    package private(set) var grey: Set<AgentAction> = []
    // The ones that are there and can't act, and why.
    package var off: Set<AgentAction> = []
    package var whyOff: String?
    package var says: Set<Said> = []
    package var naming = Naming()

    package func acts(_ action: AgentAction) -> Bool {
        (buttons + menu.joined()).contains(action) && !off.contains(action)
            && !(grey.contains(action) && !buttons.contains(action))
    }

    // A list that's all grey helps nobody.
    package var hasMenu: Bool { menu.joined().contains { !grey.contains($0) } }

    private init(
        _ icon: Icon, _ title: String, _ line: String? = nil, label: String, short: String? = nil
    ) {
        self.icon = icon
        self.title = title
        self.line = line
        self.label = label
        self.short = short
    }

    // The agent's part of the panel's menu.
    private static let items: [ReviewsMenuItem] = [
        .review, .tryAgain, .handleNow, .handleCopilot, .resolveNow, .openSession, .cancelReview,
        .cancel, .stopSession,
    ]

    // nil: there's nothing to say and nothing to offer.
    @MainActor package static func make(_ known: Known) -> AgentWork? {
        let facts = known.facts
        let offered =
            facts.row.map { ReviewsMenu.items($0, hasSession: facts.session != nil) } ?? []
        let items = items.filter {
            offered.contains($0) && ($0 != .openSession || known.canOpenSession)
        }
        let made: AgentWork? =
            switch facts.row?.state {
            case .mine(_, let state)?: own(state, known, items)
            case .toReview(let state)?: request(state, known, items)
            case .reviewed?, .closed?, nil: result(known, items)
            }
        guard var work = made ?? session(items) else { return nil }
        work.naming.isAgain =
            known.run != nil || known.facts.row?.state == .toReview(.newCommits)
            || work.title == AgentText.reviewFailed || work.line == AgentText.asked
        work.naming.hasComments = (known.facts.row?.waiting ?? 0) > 0
        if facts.session == .needsYou, work.icon != .needsYou { work = work.asks(items) }
        if work.icon == .failed, let first = work.buttons.first {
            work.label = AgentText.button(first, work.naming)
        }
        if case .mine? = known.facts.row?.state { work.naming.isYours = true }
        work.list(items)
        if known.readsOnly {
            work.off = Set((work.buttons + work.menu.joined()).filter(\.isCommand))
            work.whyOff = AgentText.isOff
            if let first = work.buttons.first, work.off.contains(first) {
                work.line = AgentText.isOff
            }
        }
        return work
    }

    // You've gone on talking to the agent, and it waits for your answer there. What's ready keeps
    // its buttons, and Overview says the rest again, as this doesn't any more.
    private func asks(_ items: [ReviewsMenuItem]) -> AgentWork {
        var work = Self.question(items)
        work.trouble = icon == .failed ? line : nil
        work.buttons += buttons.filter { if case .item = $0 { false } else { true } }
        work.naming = naming
        return work
    }

    // Review stays there when it can't start, with the reason, as a button that comes and goes
    // would only puzzle you.
    private mutating func offerLater(_ known: Known, _ items: [ReviewsMenuItem]) {
        guard let row = known.facts.row, !known.readsOnly,
            !items.contains(.review), !items.contains(.tryAgain)
        else { return }
        if row.isStoppedByChecks {
            whyOff = AgentText.checksFailed
        } else if case .reviewed = row.state {
            whyOff = AgentText.notRequested
        } else {
            return
        }
        trouble = whyOff
        buttons.append(.item(.review))
        off = [.item(.review)]
    }

    // The ones of these that are on offer.
    private mutating func offer(_ wanted: [ReviewsMenuItem], of items: [ReviewsMenuItem]) {
        buttons += wanted.filter(items.contains).map(AgentAction.item)
    }

    private mutating func list(_ items: [ReviewsMenuItem]) {
        func first(_ wanted: ReviewsMenuItem...) -> ReviewsMenuItem {
            wanted.first(where: items.contains) ?? wanted[0]
        }
        let start =
            naming.isYours
            ? [first(.handleNow, .handleCopilot), .resolveNow] : [first(.review, .tryAgain)]
        let session = [.openSession, first(.stopSession, .cancelReview, .cancel)]
        let always = start + session
        // Something that's only on offer now and then still has to be somewhere.
        let rest = items.filter { !always.contains($0) && !buttons.contains(.item($0)) }
        menu = [start + rest, session].map { $0.map(AgentAction.item) }
        grey = Set(always.filter { !items.contains($0) }.map(AgentAction.item))
    }

    // MARK: - Somebody else's

    @MainActor private static func request(
        _ state: ToReviewState, _ known: Known, _ items: [ReviewsMenuItem]
    ) -> AgentWork? {
        switch state {
        case .queued: return waiting(known.facts, isReview: true, items)
        case .trustNeeded: return notTrusted(known, items)
        case .reviewing:
            return known.facts.isUpdating
                ? working(AgentText.updating, bar: AgentText.updatingShort, known, items)
                : working(AgentText.reviewing, bar: AgentText.reviewing, known, items)
        case .failed(let reason):
            let asked = reason == RoundFailure.blocked.message(for: .review)
            var work =
                asked || known.facts.session == .needsYou
                ? AgentWork(
                    .needsYou, AgentText.question, asked ? AgentText.asked : reason,
                    label: AgentText.question)
                : AgentWork(
                    .failed, AgentText.reviewFailed,
                    reason.isEmpty ? AgentText.noReason : reason, label: AgentText.reviewFailed)
            let needsYou = work.icon == .needsYou
            if needsYou { work.offer([.openSession], of: items) }
            work.isMenu = needsYou && work.buttons.isEmpty
            work.offer([.tryAgain, .review], of: items)
            if !needsYou { work.offer([.openSession], of: items) }
            work.offerLater(known, items)
            return work
        default: break
        }
        if let result = result(known, items) { return result }
        var work = AgentWork(
            .agent, AgentText.review, AgentText.reviewLine, label: AgentText.reviewWithAgent)
        work.isQuiet = true
        if !items.contains(.review) {
            // A button that comes and goes with the checks would only puzzle you.
            guard known.facts.row?.isStoppedByChecks == true else { return nil }
            work.off = [.item(.review)]
            work.whyOff = AgentText.checksFailed
            work.line = AgentText.checksFailed
        }
        work.buttons = [.item(.review)]
        work.offer([.openSession], of: items)
        return work
    }

    // What the last review came to.
    @MainActor private static func result(
        _ known: Known, _ items: [ReviewsMenuItem]
    ) -> AgentWork? {
        guard let run = known.run else {
            guard known.facts.row?.state == .toReview(.newCommits) else { return nil }
            return old(known, items)
        }
        if let head = known.head, run.commit != head { return old(known, items) }
        let left = AgentText.findings(known.findings, of: run.findings.count)
        var work = AgentWork(
            .agent, AgentText.suggests(run.verdict),
            AgentReviewText.reason(run).map { "\($0) \(left)" } ?? left,
            label: known.findings > 0 ? AgentText.findings(known.findings) : AgentText.reviewed,
            short: known.findings > 0 ? "\(known.findings)" : nil)
        work.isQuiet = known.findings == 0
        work.says = [.findings]
        work.buttons = [.findings]
        work.offer([.openSession, .review], of: items)
        return work
    }

    @MainActor private static func old(_ known: Known, _ items: [ReviewsMenuItem]) -> AgentWork {
        var work = AgentWork(
            .commit, AgentText.newCommits, AgentText.notReviewed(known.newCommits),
            label: AgentText.reviewAgain)
        work.says = [.findings]
        work.offer([.review], of: items)
        if work.buttons.isEmpty { work.label = AgentText.newCommitsShort }
        if known.run != nil { work.buttons.append(.findings) }
        work.offer([.openSession], of: items)
        work.offerLater(known, items)
        return work
    }

    // MARK: - Your own

    @MainActor private static func own(
        _ state: ClaudeState, _ known: Known, _ items: [ReviewsMenuItem]
    ) -> AgentWork? {
        let row = known.facts.row
        var work: AgentWork
        switch state {
        case .fixing(let count):
            return working(
                AgentText.addressing(count), bar: AgentText.addressingShort, known, items)
        case .resolvingConflicts:
            return working(AgentText.resolving, bar: AgentText.resolvingShort, known, items)
        case .fixingCI: return working(AgentText.fixing, bar: AgentText.fixingShort, known, items)
        case .queued: return waiting(known.facts, isReview: false, items)
        case .trustNeeded: return notTrusted(known, items)
        case .cloning:
            work = AgentWork(.waiting, AgentText.copying, label: AgentText.copyingShort)
            work.isMenu = true
            work.offer([.cancel], of: items)
        case .proposals(let proposals, let asked, let reason):
            // Something to pick from is a question, as there's nothing to look at yet.
            let choices = row?.choices ?? 0
            let questions = asked + choices
            var ready = Ready(replies: row?.replies ?? 0, ticketEdits: row?.ticketEdits ?? 0)
            ready.fixes = proposals - choices - ready.all
            if questions > 0 {
                work = AgentWork(
                    .needsYou, AgentText.questions(questions),
                    questions == 1 ? known.question : nil, label: AgentText.question)
                work.trouble = reason
                work.isMenu = !known.canAnswer
                if known.canAnswer { work.buttons = [.item(.answerClaude)] }
            } else {
                work = AgentWork(
                    ready.icon, AgentText.ready(ready), reason ?? AgentText.review(ready),
                    label: AgentText.readyShort(ready), short: "\(ready.all)")
                work.says = ready.says
            }
            work.buttons += ready.actions
            if known.applyAll > 0 { work.buttons.append(.applyAll) }
            work.naming.ready = ready
            work.naming.applyAll = known.applyAll
            work.offer([.openSession], of: items)
        case .waitsForYou(let reason):
            work = AgentWork(.needsYou, AgentText.needsYou, reason, label: AgentText.needsYou)
            work.isMenu = !items.contains(.openSession)
            work.offer([.openSession, .tryAgain, .handleNow], of: items)
        case .unpushedChanges, .unpushedComments, .unpushedCI:
            work = AgentWork(
                .needsYou, AgentText.unpushed, AgentText.notOnGitHub(row?.unsavedFiles ?? 0),
                label: AgentText.unpushed)
            work.isMenu = !items.contains(.openSession)
            work.offer([.openSession, .tryAgain, .handleNow], of: items)
        case .askAgain:
            work = AgentWork(
                .needsYou, AgentText.notApplied, AgentText.askAgain, label: AgentText.notApplied)
            work.isMenu = !items.contains(.openSession)
            work.offer([.openSession, .tryAgain, .handleNow], of: items)
        case .error(let reason):
            work = AgentWork(
                .failed, AgentText.couldNotFinish, reason.isEmpty ? nil : reason,
                label: AgentText.couldNotFinish)
            work.offer([.tryAgain, .handleNow, .openSession], of: items)
        case .mergeReady(let reason):
            work = AgentWork(
                .merge, AgentText.resolved,
                reason
                    ?? AgentText.conflictLine(row?.merge?.files ?? [], AgentText.reviewMerge),
                label: AgentText.resolved)
            work.says = [.merge]
            work.buttons = [.merge]
            work.offer([.openSession], of: items)
        case .conflicts(let reason) where items.contains(.resolveNow):
            // Which files they're in isn't known before somebody has tried the merge.
            work = AgentWork(
                .conflict, known.conflicts ?? AgentText.conflicts,
                reason
                    ?? (known.facts.pushesMerges ? AgentText.resolvesAlone : AgentText.resolves),
                label: AgentText.resolveConflicts)
            work.says = [.conflicts]
            work.offer([.resolveNow, .openSession], of: items)
        case .conflicts, .waiting, .retryingCI, .readyToMerge, .fork:
            guard let row, let comments = comments(row, known, items) else { return nil }
            work = comments
        }
        return work
    }

    private static func comments(
        _ row: ReviewRow, _ known: Known, _ items: [ReviewsMenuItem]
    ) -> AgentWork? {
        let isCopilot = !items.contains(.handleNow)
        let count = isCopilot ? row.laterCopilot : row.waiting
        guard count > 0, !isCopilot || items.contains(.handleCopilot) else { return nil }
        var work = AgentWork(
            .agent, AgentText.comments(count),
            isCopilot
                ? AgentText.fromCopilot : AgentText.from(row.waitingFrom, row.waitingAt, known.now),
            label: AgentText.address(count), short: "\(count)")
        work.isQuiet = true
        work.offer([isCopilot ? .handleCopilot : .handleNow, .openSession], of: items)
        return work
    }

    // MARK: - Both

    private static func working(
        _ title: String, bar: String, _ known: Known, _ items: [ReviewsMenuItem]
    ) -> AgentWork {
        if known.facts.session == .needsYou {
            var work = question(items)
            work.offer([.stopSession], of: items)
            work.naming.isWorking = true
            return work
        }
        let minutes = known.facts.since.map { Int(known.now.timeIntervalSince($0)) / 60 }
        let short = minutes.flatMap(AgentText.shortTime)
        var work = AgentWork(
            .running, title, minutes.map(AgentText.elapsed),
            label: [bar, short].compactMap(\.self).joined(separator: ", "), short: short)
        work.offer([.openSession, .stopSession], of: items)
        // A click on what's going on must never stop it.
        work.isMenu = !items.contains(.openSession)
        work.naming.isWorking = true
        return work
    }

    private static func question(_ items: [ReviewsMenuItem]) -> AgentWork {
        var work = AgentWork(
            .needsYou, AgentText.question, AgentText.waitsForAnswer, label: AgentText.question)
        work.offer([.openSession], of: items)
        work.isMenu = !items.contains(.openSession)
        return work
    }

    private static func waiting(
        _ facts: AgentFacts, isReview: Bool, _ items: [ReviewsMenuItem]
    ) -> AgentWork {
        var work = AgentWork(
            .waiting, facts.isHeldUp ? AgentText.waiting : AgentText.slot(isReview: isReview),
            facts.isHeldUp
                ? AgentText.somethingElse : AgentText.running(facts.others, isReview: isReview),
            label: facts.isHeldUp ? AgentText.waiting : AgentText.slotShort)
        work.isQuiet = true
        work.isMenu = true
        work.offer([.cancelReview, .cancel], of: items)
        return work
    }

    private static func notTrusted(_ known: Known, _ items: [ReviewsMenuItem]) -> AgentWork {
        var work = AgentWork(
            .needsYou, AgentText.notTrusted,
            known.canTrust ? AgentText.trust : AgentText.trustInPanel, label: AgentText.notTrusted)
        work.isMenu = !known.canTrust
        if known.canTrust { work.buttons = [.trust] }
        work.offer([.cancelReview, .cancel], of: items)
        return work
    }

    // Nothing to do, and still a session you may want to look at.
    private static func session(_ items: [ReviewsMenuItem]) -> AgentWork? {
        guard !items.isEmpty else { return nil }
        var work = AgentWork(.agent, AgentText.session, label: AgentText.session)
        work.isQuiet = true
        work.offer([.openSession], of: items)
        work.isMenu = work.buttons.isEmpty
        return work
    }
}
