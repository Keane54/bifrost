// What there is to do about the open pull request, as Overview lists it
// (docs/behaviour/review-window.md, "Overview"). It starts from the reasons of the queue's row and
// fills in what's behind them. Several things are one point only when the data says so: a fix knows
// its conversation or that it's for the checks, two fixes can be one commit, and two remarks can be
// on the same lines of the same commit. Each keeps its own line, and none of them answers another.
// Nothing is guessed from what they're called.
import BifrostLook
import BifrostReviews
import Foundation

package struct OverviewPoint: Sendable, Equatable, Identifiable {
    package enum Icon: Sendable, Equatable {
        case failed, running, passed, talk, eye, fix, reply, edit, agent, merge, branch, conflict
        case clock, commit
    }

    // It leads to that fix.
    func has(fix id: CardID) -> Bool {
        goal == .fix(id) || (lines + said.flatMap(\.lines)).contains { $0.goal == .fix(id) }
    }

    // Where its button and each of its lines take you.
    package enum Goal: Sendable, Equatable {
        case review, sinceReview
        // One of the new ones, by itself.
        case commit(CommitID)
        case conversation(NodeID)
        case answer(NodeID)
        // A comment that isn't in a conversation, which Overview shows itself.
        case comment(String)
        case fix(CardID)
        // A reply or a ticket edit of the agent's that waits for you.
        case held(CardID)
        // The first question or reply that waits for you (ReviewPage.goal), and what nobody needs
        // any more.
        case proposals, unused
        case finding(String)
        case findings, rules
        // A comment of yours that isn't sent.
        case draft(UUID)
        case checks, merge, updateBranch, github
        // The sheet that merges the pull request, and the next one in the list. merge is the page
        // of the agent's resolved one.
        case mergePR, next
        // In the main window: the panel with the agent's questions, and the agent's session.
        case questions, session
        // The sheet with everything that goes, and the same one to ask somebody to look again.
        case submit, requestReview
    }

    package struct Line: Sendable, Equatable, Identifiable {
        package var id: String
        package var icon: Icon
        package var name: String
        package var text: String
        package var goal: Goal
    }

    // Something somebody said, in a list of several.
    package struct Said: Sendable, Equatable, Identifiable {
        package var id: String
        package var author: String
        // You'd said something there before.
        package var isAnswer: Bool
        package var at: Date
        package var isNew: Bool
        // nil: about the whole pull request.
        package var place: String?
        package var text: String
        package var goal: Goal
        // The findings on the same lines.
        package var lines: [Line] = []
        package var name: String { "\(author) \(isAnswer ? "replied" : "commented")" }
    }

    package var id: String
    package var icon: Icon
    package var name: String
    package var at: Date?
    package var isNew = false
    package var text: String?
    // "FilesPage.swift:12", or "View review", which takes you there.
    package var place: String?
    package var placeGoal: Goal?
    package var button: String?
    package var goal: Goal?
    // What belongs to it.
    package var lines: [Line] = []
    // The ones it lists once you open it.
    package var commits: NewCommits?
    // The same for what was said. With only one of those the point is about that itself.
    package var said: [Said] = []

    // It's one line until you open it.
    var fold: TalkFold? {
        if !said.isEmpty { return .said }
        return commits?.list.isEmpty == false ? .commits : nil
    }
}

// What's known about it, for the points.
package struct OverviewFacts: Sendable, Equatable {
    package struct Talk: Sendable, Equatable {
        package var id: NodeID
        package var talk: PRText.Talk
        package var place: FindingPlace?
        // The commit that place is in.
        package var commit: CommitID?
        // What you've written there and not sent.
        package var isDrafted = false
        package var isFinished = false
        // You'd said something there before.
        package var isAnswer = false
    }

    package struct Fix: Sendable, Equatable {
        package var id: CardID
        package var item: NodeID
        package var commit: CommitID
        package var state: String
        package var title: String
        var key: String { "fix-\(item.text)" }
    }

    // A reply or a ticket edit the agent has ready.
    package struct Held: Sendable, Equatable {
        package var id: CardID
        package var item: NodeID
        package var isReply: Bool
        // "Reply ready", with the start of it.
        package var state: String
        package var text: String
        var key: String { "held-\(item.text)" }
    }

    package struct Finding: Sendable, Equatable {
        package var id: String
        package var text: String
        package var place: FindingPlace?
        package var commit: CommitID?
    }

    // Somebody who wants something changed, with what they said about it.
    package struct Change: Sendable, Equatable {
        package var id: String
        package var author: String
        package var at: Date?
        package var text: String
        // The first conversation of theirs that's open.
        package var conversation: NodeID?
        // There are commits they haven't seen, and they can be asked to look at those.
        package var canAsk = false
    }

    package var row: PRQueueRow
    package var viewer = ""
    package var changes: [Change] = []
    // The conversations that wait for you, and the comments on the whole that do, the newest
    // first. nil: they're not there yet.
    package var talks: [Talk]?
    package var comments: [PRText.Talk.Said] = []
    // They're all of GitHub's last answer. Otherwise the row can know of a newer one.
    package var hasAllTalk = true
    // The names of the checks that failed. nil: not known.
    package var failed: [String]?
    // The ones of them that don't have to pass.
    package var optional: Set<String> = []
    package var fixes: [Fix] = []
    package var held: [Held] = []
    package var findings: [Finding] = []
    package var hasMerge = false
    // "9 of 11 files remaining since your review".
    package var filesLeft: String?
    // What was pushed after your review.
    package var commits: NewCommits?
    package var hasStarted = false
    package var canUpdate = false
    package var merge = MergeWay.onGitHub(nil)
    // Whether there's a main window to answer in, and a session to open there.
    package var canAnswer = false
    package var hasSession = false
    // What the agent's strip over the points says already. nil: there's no strip.
    package var agent: Set<AgentWork.Said>?

    package init(row: PRQueueRow) { self.row = row }
}

package enum OverviewPoints {
    // The reasons of the row that are only about how the agent stands, which its strip always says.
    static let agentsReasons: Set<String> = [
        "New commits since Huginn\u{2019}s review", RowText.reviewFailed, RowText.requiresTrust,
        RowText.unpushed, RowText.notApplied, RowText.agentError,
    ]

    private enum Node: Hashable {
        case checks, talk(NodeID), fix(CardID), held(CardID), finding(String)
    }

    package static func all(_ facts: OverviewFacts) -> [OverviewPoint] {
        var maker = Maker(facts: facts)
        for reason in [facts.row.reason] + facts.row.others where !isSaid(reason, facts) {
            maker.add(reason)
        }
        maker.addRest()
        return folded(maker.points)
    }

    // Two or more things people said are one point, where the first of them would be. One with a
    // fix or a failed check, and one you've started to answer, stays by itself.
    private static func folded(_ points: [OverviewPoint]) -> [OverviewPoint] {
        let said = points.flatMap(\.said).sorted { $0.at > $1.at }
        guard said.count > 1, let first = points.firstIndex(where: { !$0.said.isEmpty }) else {
            return points.map { point in
                var point = point
                point.said = []
                return point
            }
        }
        let what = said.allSatisfy(\.isAnswer) ? "replies" : "comments"
        let all = OverviewPoint(
            id: "said", icon: .talk, name: "\(said.count) new \(what)", at: said[0].at,
            isNew: said.contains(where: \.isNew), text: from(said.map(\.author)), button: "View",
            goal: said[0].goal, said: said)
        var points = points
        points[first] = all
        return points.filter { $0.said.isEmpty || $0.id == all.id }
    }

    // "From a", "From a and b", "From a and 2 others".
    private static func from(_ authors: [String]) -> String {
        var seen: Set<String> = []
        let names = authors.filter { seen.insert($0).inserted }
        let rest =
            switch names.count {
            case ...1: ""
            case 2: " and \(names[1])"
            default: " and \(names.count - 1) others"
            }
        return "From \(names.first ?? "")\(rest)"
    }

    private static func isSaid(_ reason: PRReason, _ facts: OverviewFacts) -> Bool {
        guard let agent = facts.agent else { return false }
        if agentsReasons.contains(reason.text) { return true }
        switch reason.about {
        case .questions, .input: return true
        case .findings: return agent.contains(.findings)
        // The ones that belong to a comment stay with that, so only the row's own words go.
        case .fixes: return agent.contains(.fixes)
        case .replies: return agent.contains(.replies)
        case .ticketEdits: return agent.contains(.ticketEdits)
        default: break
        }
        return switch reason.step {
        case .resolve: agent.contains(.conflicts)
        case .push: agent.contains(.merge)
        default: false
        }
    }

    private struct Maker {
        let facts: OverviewFacts
        let groups: [[Node]]
        var points: [OverviewPoint] = []
        private var done: Set<Int> = []
        private var hasWords = false

        init(facts: OverviewFacts) {
            self.facts = facts
            groups = OverviewPoints.groups(facts)
        }

        mutating func add(_ reason: PRReason) {
            switch reason.about {
            case .words:
                guard let talks = facts.talks else { return points.append(plain(reason)) }
                // Once is enough, as they all come then.
                guard !hasWords else { return }
                hasWords = true
                if isMissing(reason, in: talks) { points.append(plain(reason)) }
                for talk in talks { add(.talk(talk.id), reason) }
                points += facts.comments.map { general($0, reason) }
            case .changes:
                guard !facts.changes.isEmpty else { return points.append(plain(reason)) }
                points += facts.changes.map { asked($0, reason) }
            case .checks:
                guard facts.failed?.isEmpty == false else {
                    return points.append(plain(reason))
                }
                add(.checks, reason)
            case .fixes:
                guard !facts.fixes.isEmpty else { return points.append(plain(reason)) }
                addFixes()
            case .replies, .ticketEdits:
                let isReply = reason.about == .replies
                guard facts.held.contains(where: { $0.isReply == isReply }) else {
                    return points.append(plain(reason))
                }
                addHeld(isReply: isReply)
            case .findings:
                guard !facts.findings.isEmpty else { return points.append(plain(reason)) }
                addFindings()
            // The ones since your review have a point of their own, and once is enough.
            case .commits where facts.commits != nil: return
            // The conversations themselves are points here.
            case .more: return
            case .commits, .questions, .input, nil:
                let point = plain(reason)
                // There's nothing to do about it, so it's a word more about the request.
                guard point.button == nil,
                    let request = points.firstIndex(where: { $0.goal == .review })
                else { return points.append(point) }
                points[request].text = [points[request].text, point.name].compactMap(\.self)
                    .joined(separator: " \u{00b7} ")
            }
        }

        // What the row is about came after what could be read here. Once all of it is there, one
        // that isn't among it has been answered.
        private func isMissing(_ reason: PRReason, in talks: [OverviewFacts.Talk]) -> Bool {
            guard !facts.hasAllTalk, let at = reason.at else { return false }
            let said = talks.compactMap(\.talk.said.last) + facts.comments
            return !said.contains { $0.at >= at }
        }

        // What the row doesn't say, or not yet.
        mutating func addRest() {
            if let commits = facts.commits {
                // It's what a request to look again is about, so it comes right after that.
                let request = points.firstIndex { $0.goal == .review }
                points.insert(pushed(commits), at: request.map { $0 + 1 } ?? points.endIndex)
            }
            for talk in facts.talks ?? [] { add(.talk(talk.id), nil) }
            addFixes()
            addHeld(isReply: true)
            addHeld(isReply: false)
            addFindings()
            if facts.hasMerge, facts.agent?.contains(.merge) != true,
                !points.contains(where: { $0.goal == .merge })
            {
                points.append(plain(PRReason(RowText.conflictsResolved, step: .push)))
            }
        }

        private mutating func addFixes() {
            let isSaid = facts.agent?.contains(.fixes) == true
            for fix in facts.fixes {
                let isAlone = groups.first { $0.contains(.fix(fix.id)) }?.allSatisfy {
                    if case .fix = $0 { true } else { false }
                }
                if isSaid, isAlone == true { continue }
                add(.fix(fix.id), nil)
            }
        }

        // The same for a reply or an edit whose conversation isn't a point.
        private mutating func addHeld(isReply: Bool) {
            let isSaid = facts.agent?.contains(isReply ? .replies : .ticketEdits) == true
            for held in facts.held where held.isReply == isReply {
                if isSaid, groups.contains([.held(held.id)]) { continue }
                add(.held(held.id), nil)
            }
        }

        // The ones that are on their own are one point, however many there are.
        private mutating func addFindings() {
            let alone = groups.indices.filter { index in
                !done.contains(index)
                    && groups[index].allSatisfy { if case .finding = $0 { true } else { false } }
            }
            let findings = alone.flatMap { groups[$0] }.compactMap(finding)
            done.formUnion(alone)
            guard facts.agent?.contains(.findings) != true else { return }
            guard let first = findings.first else { return }
            let isOne = findings.count == 1
            points.append(
                OverviewPoint(
                    id: "findings", icon: .agent,
                    name: isOne ? "1 finding" : "\(findings.count) findings",
                    text: findings.map { OverviewPoints.title($0.text) }
                        .joined(separator: " \u{00b7} "),
                    button: "View", goal: isOne ? .finding(first.id) : .findings))
        }

        private mutating func add(_ node: Node, _ reason: PRReason?) {
            guard let index = groups.firstIndex(where: { $0.contains(node) }),
                done.insert(index).inserted
            else { return }
            points.append(joined(groups[index], reason))
        }

        // The first says what's wrong, the others are lines under it, and there's one thing to do.
        private func joined(_ group: [Node], _ reason: PRReason?) -> OverviewPoint {
            let talks = group.compactMap(talk)
            // Two that are one commit are one fix.
            var commits: Set<CommitID> = []
            let fixes = group.compactMap(fix).filter { commits.insert($0.commit).inserted }
            let findings = group.compactMap(finding)
            let held = group.compactMap(held)
            var point: OverviewPoint
            var lines: [OverviewPoint.Line] = []
            if group.contains(.checks) {
                let names = facts.failed ?? []
                point = OverviewPoint(
                    id: "checks", icon: .failed,
                    name: names.count == 1
                        ? "\(names[0]) failed" : "\(names.count) checks failed",
                    at: reason?.at, isNew: reason?.isNew ?? false,
                    text: checks(names), button: "View", goal: .checks)
                lines += talks.map(line)
            } else if let first = talks.first {
                point = said(first, reason)
                lines += talks.dropFirst().map(line)
            } else if let one = held.first {
                // A comment has one thing ready for it at most, so there's nothing else here.
                point = OverviewPoint(
                    id: one.key, icon: icon(one), name: one.state, text: one.text)
            } else {
                // Only fixes that are one commit.
                point = OverviewPoint(
                    id: fixes.first?.key ?? "fix", icon: .fix,
                    name: fixes.first?.state ?? "", text: fixes.first?.title)
            }
            lines += findings.map {
                OverviewPoint.Line(
                    id: "finding-\($0.id)", icon: .agent, name: "Finding",
                    text: OverviewPoints.title($0.text), goal: .finding($0.id))
            }
            // The point itself is about the first when there's nothing else in it.
            lines += fixes.dropFirst(point.icon == .fix ? 1 : 0).map {
                OverviewPoint.Line(
                    id: $0.key, icon: .fix, name: $0.state, text: $0.title, goal: .fix($0.id))
            }
            if !talks.isEmpty || group.contains(.checks) {
                lines += held.map {
                    OverviewPoint.Line(
                        id: $0.key, icon: icon($0), name: $0.state, text: $0.text,
                        goal: .held($0.id))
                }
            }
            if let fix = fixes.first {
                point.button = "View fix"
                point.goal = .fix(fix.id)
            } else if let one = held.first, !talks.contains(where: \.isDrafted) {
                point.button = one.isReply ? "View reply" : "View ticket edit"
                point.goal = .held(one.id)
            }
            point.lines = lines
            if talks.count + findings.count == group.count, !talks.contains(where: \.isDrafted) {
                point.said = talks.compactMap { said($0, seen: reason?.seen) }
                if !point.said.isEmpty { point.said[0].lines = lines.filter { $0.icon == .agent } }
            }
            return point
        }

        private func icon(_ held: OverviewFacts.Held) -> OverviewPoint.Icon {
            held.isReply ? .reply : .edit
        }

        // It takes you to what they said, or else to the first thing they said about the code.
        private func asked(_ change: OverviewFacts.Change, _ reason: PRReason) -> OverviewPoint {
            let line = OverviewPoints.line(change.text)
            let goal: OverviewPoint.Goal =
                !line.isEmpty
                ? .comment(change.id) : change.conversation.map { .conversation($0) } ?? .github
            var point = OverviewPoint(
                id: "changes-\(change.author)", icon: .talk,
                name: "\(change.author) requested changes", at: change.at, isNew: reason.isNew,
                text: line.isEmpty ? nil : "\u{201c}\(line)\u{201d}",
                button: goal == .github ? "Open on GitHub" : "View", goal: goal)
            // With one of their conversations open there's still something to do first.
            if change.canAsk, change.conversation == nil {
                if !line.isEmpty { (point.place, point.placeGoal) = ("View review", goal) }
                (point.button, point.goal) = ("Request review\u{2026}", .requestReview)
            }
            return point
        }

        private func pushed(_ commits: NewCommits) -> OverviewPoint {
            OverviewPoint(
                id: "commits", icon: .commit, name: CommitText.name(commits), at: commits.at,
                text: commits.isReplaced ? CommitText.replaced : nil,
                button: CommitText.button(commits), goal: .sinceReview, commits: commits)
        }

        // "build and tests, and lint (optional)". The name of a single one is in the heading.
        private func checks(_ names: [String]) -> String? {
            guard names.count > 1 else {
                return names.contains(where: facts.optional.contains) ? "Optional" : nil
            }
            let required = names.filter { !facts.optional.contains($0) }
            let optional = names.filter(facts.optional.contains).map { "\($0) (optional)" }
            return [required, optional].filter { !$0.isEmpty }.map(MergeNeed.joined)
                .joined(separator: ", and ")
        }

        private func said(_ one: OverviewFacts.Talk, seen: Date?) -> OverviewPoint.Said? {
            one.talk.lastByPerson.map { last in
                OverviewPoint.Said(
                    id: one.id.text, author: last.author, isAnswer: one.isAnswer, at: last.at,
                    isNew: seen.map { last.at > $0 } ?? false, place: one.talk.place,
                    text: "\u{201c}\(OverviewPoints.line(last.text))\u{201d}",
                    goal: .conversation(one.id))
            }
        }

        private func said(_ one: OverviewFacts.Talk, _ reason: PRReason?) -> OverviewPoint {
            let last = one.talk.lastByPerson
            let seen = reason?.seen
            let button =
                one.isDrafted
                ? (one.isFinished ? "View draft" : "Continue reply")
                : "View"
            return OverviewPoint(
                id: one.id.text, icon: .talk, name: name(one), at: last?.at,
                isNew: seen.flatMap { seen in last.map { $0.at > seen } } ?? false,
                text: "\u{201c}\(OverviewPoints.line(last?.text ?? ""))\u{201d}",
                place: one.talk.place, placeGoal: .conversation(one.id), button: button,
                goal: button == "Continue reply" ? .answer(one.id) : .conversation(one.id))
        }

        private func name(_ one: OverviewFacts.Talk) -> String {
            "\(one.talk.lastByPerson?.author ?? "") \(one.isAnswer ? "replied" : "commented")"
        }

        private func line(_ one: OverviewFacts.Talk) -> OverviewPoint.Line {
            OverviewPoint.Line(
                id: one.id.text, icon: .talk, name: name(one),
                text: "\u{201c}\(OverviewPoints.line(one.talk.lastByPerson?.text ?? ""))\u{201d}",
                goal: .conversation(one.id))
        }

        private func general(_ comment: PRText.Talk.Said, _ reason: PRReason) -> OverviewPoint {
            let said = OverviewPoint.Said(
                id: comment.id, author: comment.author, isAnswer: false, at: comment.at,
                isNew: reason.seen.map { comment.at > $0 } ?? false,
                text: "\u{201c}\(OverviewPoints.line(comment.text))\u{201d}",
                goal: .comment(comment.id))
            return OverviewPoint(
                id: said.id, icon: .talk, name: said.name, at: said.at, isNew: said.isNew,
                text: said.text, button: "View", goal: said.goal, said: [said])
        }

        private func plain(_ reason: PRReason) -> OverviewPoint {
            var point = OverviewPoint(
                id: reason.text, icon: icon(reason), name: reason.text, at: reason.at,
                isNew: reason.isNew)
            switch reason.step {
            case .review, .reReview:
                // Everything a request says has this step, so only the first has the button.
                guard !points.contains(where: { $0.goal == .review }) else { break }
                point.text = facts.filesLeft
                point.button = facts.hasStarted ? "Resume review" : "Review"
                point.goal = .review
            case .reply where reason.about == .questions && facts.canAnswer:
                point.button = "Answer"
                point.goal = .questions
            case .reply where reason.about == .input && facts.hasSession:
                point.button = "Open session"
                point.goal = .session
            case .push:
                point.button = "View merge"
                point.goal = .merge
            case .update where facts.canUpdate:
                point.button = "Update branch\u{2026}"
                point.goal = .updateBranch
            case .merge:
                let ready = "Ready to merge"
                if reason.text != ready {
                    // The time is the approval's.
                    (point.name, point.text, point.at) = (ready, reason.text, nil)
                }
                if let note = facts.merge.note {
                    let said = [point.text, note].compactMap(\.self)
                    point.text = said.joined(separator: " \u{00b7} ")
                }
                (point.button, point.goal) = (facts.merge.button, facts.merge.goal)
            case .resolve:
                point.button = "Open on GitHub"
                point.goal = .github
            case .fix where reason.about == .checks:
                point.button = "View"
                point.goal = .checks
            // What they said couldn't be read.
            case .reply where reason.about == .words && facts.talks != nil:
                point.button = "Open on GitHub"
                point.goal = .github
            case .fix:
                point.button = "Open on GitHub"
                point.goal = .github
            default: break
            }
            return point
        }

        private func icon(_ reason: PRReason) -> OverviewPoint.Icon {
            if reason.about == .checks { return .failed }
            if reason.about == .questions || reason.about == .input { return .agent }
            switch reason.step {
            case .review, .reReview: return .eye
            case .push: return .merge
            case .update: return .branch
            case .resolve: return .conflict
            case .merge: return .passed
            case .reply, .fix: return .talk
            case .view: break
            }
            if reason.about == .fixes { return .fix }
            if reason.about == .replies { return .reply }
            if reason.about == .ticketEdits { return .edit }
            if reason.about == .findings { return .agent }
            if reason.text == "Checks running" || reason.text == "Waiting for GitHub" {
                return .running
            }
            return facts.row.group == .closed ? .merge : .clock
        }

        private func talk(_ node: Node) -> OverviewFacts.Talk? {
            guard case .talk(let id) = node else { return nil }
            return facts.talks?.first { $0.id == id }
        }

        private func fix(_ node: Node) -> OverviewFacts.Fix? {
            guard case .fix(let id) = node else { return nil }
            return facts.fixes.first { $0.id == id }
        }

        private func held(_ node: Node) -> OverviewFacts.Held? {
            guard case .held(let id) = node else { return nil }
            return facts.held.first { $0.id == id }
        }

        private func finding(_ node: Node) -> OverviewFacts.Finding? {
            guard case .finding(let id) = node else { return nil }
            return facts.findings.first { $0.id == id }
        }
    }

    // MARK: - What belongs together

    private static func groups(_ facts: OverviewFacts) -> [[Node]] {
        let talks = facts.talks ?? []
        var groups: [[Node]] = facts.failed?.isEmpty == false ? [[.checks]] : []
        groups += talks.map { [.talk($0.id)] }
        groups += facts.findings.map { [.finding($0.id)] }
        groups += facts.fixes.map { [.fix($0.id)] }
        groups += facts.held.map { [.held($0.id)] }

        func join(_ one: Node, _ other: Node) {
            guard let left = groups.firstIndex(where: { $0.contains(one) }),
                let right = groups.firstIndex(where: { $0.contains(other) }), left != right
            else { return }
            let (first, last) = (min(left, right), max(left, right))
            groups[first] += groups.remove(at: last)
        }

        for (index, fix) in facts.fixes.enumerated() {
            join(.fix(fix.id), fix.item == CIHold.item ? .checks : .talk(fix.item))
            for other in facts.fixes[..<index] where other.commit == fix.commit {
                join(.fix(fix.id), .fix(other.id))
            }
        }
        for held in facts.held { join(.held(held.id), .talk(held.item)) }
        // Lines only have the same number in the same commit.
        typealias Placed = (node: Node, place: FindingPlace, commit: CommitID)
        func placed(_ node: Node, _ place: FindingPlace?, _ commit: CommitID?) -> Placed? {
            guard let place, let commit else { return nil }
            return (node, place, commit)
        }
        let all =
            talks.compactMap { placed(.talk($0.id), $0.place, $0.commit) }
            + facts.findings.compactMap { placed(.finding($0.id), $0.place, $0.commit) }
        for (index, one) in all.enumerated() {
            for other in all[..<index]
            where one.commit == other.commit && isShared(one.place, other.place) {
                join(one.node, other.node)
            }
        }
        return groups
    }

    private static func isShared(_ one: FindingPlace, _ other: FindingPlace) -> Bool {
        one.path == other.path && one.side == other.side
            && (one.startLine ?? one.line) <= other.line
            && (other.startLine ?? other.line) <= one.line
    }

    // A comment as one line: its own words, without what it quotes, its blocks of code, its tags
    // and the marks of Markdown. When there's nothing else in it, it's all there.
    static func line(_ text: String) -> String {
        let text = start(text)
        let own = text.replacing(/```[\s\S]*?(```|$)/, with: " ")
            .split(whereSeparator: \.isNewline)
            .filter { !$0.starts(with: /\s*>/) }
            .map { $0.replacing(/^\s*(#{1,6}|[-*+])\s+/, with: "") }
            .joined(separator: " ")
        let line = plain(own)
        return line.isEmpty ? plain(text) : line
    }

    // A finding says what it's about in its first line.
    static func title(_ text: String) -> String {
        line(text.split(maxSplits: 1, whereSeparator: \.isNewline).first.map(String.init) ?? "")
    }

    // Two lines are all that shows, and this is made each time a list is drawn. An answer by mail
    // can start with a long quote, so what's counted is what comes after it.
    private static func start(_ text: String) -> String {
        var rest = text[...]
        while rest.first(where: { !$0.isWhitespace }) == ">" {
            let quote = rest.firstIndex(of: ">") ?? rest.startIndex
            let end = rest[quote...].firstIndex(where: \.isNewline)
            rest = end.map { rest[rest.index(after: $0)...] } ?? ""
        }
        return String((rest.isEmpty ? text[...] : rest).prefix(1000))
    }

    // Neither half of the pattern can go past a place where it could begin again.
    private static func plain(_ text: String) -> String {
        HTMLToken.words(text).replacing(/!?\[([^\[\]]*)\]\([^()]*\)/) { $0.output.1 }
            .replacing("**", with: "").replacing("`", with: "")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

// The files of a large pull request by their top folder, so you can see where the work is.
package struct FolderCount: Sendable, Equatable, Identifiable {
    // nil: beside every folder.
    package var folder: String?
    package var files = 0
    package var viewed = 0
    package var added = 0
    package var removed = 0
    // The first one you haven't viewed, or the first of all when you've viewed them all.
    package var first: String
    package var id: String { folder ?? "" }

    // Fewer files are quicker to read in the list.
    package static let least = 41

    package static func all(_ rows: [FileList.Row]) -> [FolderCount] {
        var order: [String?] = []
        var counts: [String?: FolderCount] = [:]
        for row in rows where row.counts {
            let parts = row.path.split(separator: "/")
            let folder = parts.count > 1 ? String(parts[0]) : nil
            if counts[folder] == nil { order.append(folder) }
            var count = counts[folder] ?? FolderCount(folder: folder, first: row.path)
            if row.viewed != .yes, count.viewed == count.files { count.first = row.path }
            count.files += 1
            count.viewed += row.viewed == .yes ? 1 : 0
            count.added += row.added
            count.removed += row.removed
            counts[folder] = count
        }
        return order.compactMap { counts[$0] }
    }
}
