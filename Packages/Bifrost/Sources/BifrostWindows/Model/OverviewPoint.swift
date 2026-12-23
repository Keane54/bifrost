// What there is to do about the open pull request, as Overview lists it
// (docs/behaviour/review-window.md, "Overview"). It starts from the reasons of the queue's row and
// fills in what's behind them. Several things are one point only when the data says so: a fix knows
// its conversation or that it's for the checks, two fixes can be one commit, and two remarks can be
// on the same lines of the same commit. Each keeps its own line, and none of them answers another.
// Nothing is guessed from what they're called.
import BifrostReviews
import Foundation

package struct OverviewPoint: Sendable, Equatable, Identifiable {
    package enum Icon: Sendable, Equatable {
        case failed, running, passed, talk, eye, fix, agent, merge, branch, conflict, clock, commit
    }

    // Where its button and each of its lines take you.
    package enum Goal: Sendable, Equatable {
        case review, sinceReview
        case conversation(NodeID)
        case answer(NodeID)
        // A comment that isn't in a conversation, which Overview shows itself.
        case comment(String)
        case fix(CardID)
        case finding(String)
        case findings
        // A comment of yours that isn't sent.
        case draft(UUID)
        case checks, merge, updateBranch, github
        // In the main window: the panel with the agent's questions, and the agent's session.
        case questions, session
        // The sheet with everything that goes.
        case submit
    }

    package struct Line: Sendable, Equatable, Identifiable {
        package var id: String
        package var icon: Icon
        package var name: String
        package var text: String
        package var goal: Goal
    }

    package var id: String
    package var icon: Icon
    package var name: String
    package var at: Date?
    package var isNew = false
    package var text: String?
    // "FilesPage.swift:12", which takes you there.
    package var place: String?
    package var placeGoal: Goal?
    package var button: String?
    package var goal: Goal?
    // What belongs to it.
    package var lines: [Line] = []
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
    }

    package var row: PRQueueRow
    package var viewer = ""
    package var changes: [Change] = []
    // The conversations that wait for you, and the newest comment on the whole that does. nil:
    // they're not there yet.
    package var talks: [Talk]?
    package var comment: PRText.Talk.Said?
    // The names of the checks that failed. nil: not known.
    package var failed: [String]?
    // The ones of them that don't have to pass.
    package var optional: Set<String> = []
    package var fixes: [Fix] = []
    package var findings: [Finding] = []
    package var hasMerge = false
    // "9 of 11 files remaining since your review".
    package var filesLeft: String?
    // What was pushed after your review.
    package var commits: NewCommits?
    package var hasStarted = false
    package var canUpdate = false
    // Whether there's a main window to answer in, and a session to open there.
    package var canAnswer = false
    package var hasSession = false

    package init(row: PRQueueRow) { self.row = row }
}

package enum OverviewPoints {
    private enum Node: Hashable {
        case checks, talk(NodeID), fix(CardID), finding(String)
    }

    package static func all(_ facts: OverviewFacts) -> [OverviewPoint] {
        var maker = Maker(facts: facts)
        for reason in [facts.row.reason] + facts.row.others { maker.add(reason) }
        maker.addRest()
        return maker.points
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
                for talk in talks { add(.talk(talk.id), reason) }
                if let comment = facts.comment { points.append(general(comment, reason)) }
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
            case .findings:
                guard !facts.findings.isEmpty else { return points.append(plain(reason)) }
                addFindings()
            // The ones since your review have a point of their own, and once is enough.
            case .commits where facts.commits != nil: return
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

        // What the row doesn't say, or not yet.
        mutating func addRest() {
            if let commits = facts.commits {
                // It's what a request to look again is about, so it comes right after that.
                let request = points.firstIndex { $0.goal == .review }
                points.insert(pushed(commits), at: request.map { $0 + 1 } ?? points.endIndex)
            }
            for talk in facts.talks ?? [] { add(.talk(talk.id), nil) }
            addFixes()
            addFindings()
            if facts.hasMerge, !points.contains(where: { $0.goal == .merge }) {
                points.append(plain(PRReason("Conflicts resolved, not pushed", step: .push)))
            }
        }

        private mutating func addFixes() {
            for fix in facts.fixes { add(.fix(fix.id), nil) }
        }

        // The ones that are on their own are one point, however many there are.
        private mutating func addFindings() {
            let alone = groups.indices.filter { index in
                !done.contains(index)
                    && groups[index].allSatisfy { if case .finding = $0 { true } else { false } }
            }
            let findings = alone.flatMap { groups[$0] }.compactMap(finding)
            done.formUnion(alone)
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
            if let fix = fixes.first {
                point.button = "View fix"
                point.goal = .fix(fix.id)
            }
            point.lines = lines
            return point
        }

        // It takes you to what they said, or else to the first thing they said about the code.
        private func asked(_ change: OverviewFacts.Change, _ reason: PRReason) -> OverviewPoint {
            let line = OverviewPoints.line(change.text)
            let goal: OverviewPoint.Goal =
                !line.isEmpty
                ? .comment(change.id) : change.conversation.map { .conversation($0) } ?? .github
            return OverviewPoint(
                id: "changes-\(change.author)", icon: .talk,
                name: "\(change.author) requested changes", at: change.at, isNew: reason.isNew,
                text: line.isEmpty ? nil : "\u{201c}\(line)\u{201d}",
                button: goal == .github ? "Open on GitHub" : "View", goal: goal)
        }

        private func pushed(_ commits: NewCommits) -> OverviewPoint {
            OverviewPoint(
                id: "commits", icon: .commit, name: OverviewPoints.name(commits), at: commits.at,
                text: commits.titles.isEmpty
                    ? nil : commits.titles.joined(separator: " \u{00b7} "),
                button: "View", goal: .sinceReview)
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

        private func said(_ one: OverviewFacts.Talk, _ reason: PRReason?) -> OverviewPoint {
            let last = one.talk.said.last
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
            "\(one.talk.said.last?.author ?? "") \(one.isAnswer ? "replied" : "commented")"
        }

        private func line(_ one: OverviewFacts.Talk) -> OverviewPoint.Line {
            OverviewPoint.Line(
                id: one.id.text, icon: .talk, name: name(one),
                text: "\u{201c}\(OverviewPoints.line(one.talk.said.last?.text ?? ""))\u{201d}",
                goal: .conversation(one.id))
        }

        private func general(_ comment: PRText.Talk.Said, _ reason: PRReason) -> OverviewPoint {
            OverviewPoint(
                id: comment.id, icon: .talk, name: "\(comment.author) commented", at: comment.at,
                isNew: reason.seen.map { comment.at > $0 } ?? false,
                text: "\u{201c}\(OverviewPoints.line(comment.text))\u{201d}", button: "View",
                goal: .comment(comment.id))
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
                point.button = "Open on GitHub"
                point.goal = .github
            case .resolve:
                point.button = "Open on GitHub"
                point.goal = .github
            case .fix where reason.about == .checks:
                point.button = "View"
                point.goal = .checks
            // What they said couldn't be read.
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

    // A comment as one line: its own words, without what it quotes, its blocks of code and the
    // marks of Markdown. When there's nothing else in it, it's all there.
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

    package static func name(_ commits: NewCommits) -> String {
        switch commits.count {
        case 1: "1 new commit"
        case let count?: "\(count) new commits"
        case nil: "New commits since your review"
        }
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
        text.replacing(/!?\[([^\[\]]*)\]\([^()]*\)/) { $0.output.1 }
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
            count.files += 1
            count.viewed += row.viewed == .yes ? 1 : 0
            count.added += row.added
            count.removed += row.removed
            counts[folder] = count
        }
        return order.compactMap { counts[$0] }
    }
}
