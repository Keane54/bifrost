// The rows of Overview: how the merge stands, the new commits, what's been said to you and how the
// agent stands, each in one line that opens or leads somewhere (docs/behaviour/review-window.md,
// "The rows"). They're worked out from what the page knows already, and each time it's drawn, so
// nothing in here may go through a text or a list of files. ReviewPage+Overview has the facts.
import BifrostFoundation
import BifrostReviews
import Foundation

// What stands in front of a row or a line.
package enum OverviewIcon: Sendable, Equatable {
    case state(MergeNeed.State)
    case badge(PRBadge)
    case passed, talk, agent, branch, clock, commit
}

package struct OverviewRow: Sendable, Equatable, Identifiable {
    // In their order from the top.
    package enum Kind: Sendable, Hashable {
        case merge, commits, replies, huginn
    }

    // One line of the opened Merge row. Without an icon it's a grey one, for what's optional and
    // what's met.
    package struct Line: Sendable, Equatable, Identifiable {
        package var icon: OverviewIcon?
        package var text: String
        package var detail: String?
        package var goal: ReviewGoal?
        package var id: String { text }
    }

    package var kind: Kind
    package var icon: OverviewIcon
    package var name: String
    package var summary = ""
    // "From 14:02": it couldn't be read again, so it's as old as that.
    package var from: String?
    // It opens in its place.
    package var opens = false
    // It leads there and doesn't open.
    package var goal: ReviewGoal?
    package var lines: [Line] = []
    package var id: Kind { kind }

    // What Overview shows, once GitHub has answered. One that turned up later would push down
    // whatever is under it.
    package static func all(
        _ merge: Merge, _ commits: Commits, _ replies: Replies, huginn: Huginn
    ) -> [OverviewRow] {
        [self.merge(merge), self.commits(commits), self.replies(replies), self.huginn(huginn)]
            .compactMap(\.self)
    }
}

// MARK: - The merge

extension OverviewRow {
    package struct Merge: Sendable, Equatable {
        package enum Read: Sendable, Equatable { case loading, failed, done }

        // What became of merging it from here.
        package enum Outcome: Sendable, Equatable {
            case merging
            case merged(into: String)
            // It surely didn't go, for this reason.
            case refused(String)
            // It may have gone, or it has been looked for and isn't there.
            case inDoubt(String)
        }

        // What became of updating the branch.
        package struct Update: Sendable, Equatable {
            package var state: MergeNeed.State
            package var text: String

            package init(_ state: MergeNeed.State, _ text: String) {
                self.state = state
                self.text = text
            }
        }

        package var read = Read.loading
        // When what's up is from, once it couldn't be read again.
        package var from: String?
        package var state = PRLifecycle.open
        package var base = ""
        package var needs: [MergeNeed] = []
        package var outcome: Outcome?
        // There's another pull request after it.
        package var hasNext = false
        package var isDraft = false
        // What became of making it ready for review, and who'll be asked.
        package var draftMessage: String?
        package var draftNote: String?
        package var update: Update?
        // Why the branch can't be updated, although it's behind.
        package var hold: String?
        package var canUpdate = false
        // The list says that merging is what's next, with who approved it, and what to know about
        // it, such as a queue.
        package var isNext = false
        package var listed: String?
        package var note: String?
        // The words of whoever asked for changes, and the first conversation that's open.
        package var changes: ReviewGoal?
        package var talk: ReviewGoal?

        package init() {}
    }

    // It's always there, and it's the first.
    package static func merge(_ known: Merge) -> OverviewRow {
        var row = OverviewRow(kind: .merge, icon: .clock, name: "Merge status")
        row.from = known.from
        let base = withoutHiddenCharacters(known.base)
        if case .merged(let into)? = known.outcome {
            return merged(row, into: into, hasNext: known.hasNext)
        }
        if known.state == .merged { return merged(row, into: known.base, hasNext: false) }
        if known.state == .closed {
            (row.icon, row.name, row.summary) = (.badge(.closed), "Closed", "Not merged")
            return row
        }
        let open = known.needs.filter(\.isWaitedFor)
        let blocks = open.filter { $0.state == .failed }
        row.lines = lines(known, open)
        switch known.outcome {
        case .merging?:
            (row.icon, row.name) = (.state(.running), "Merging")
            if !base.isEmpty { row.summary = "Into \(base)" }
        case .refused(let why)?:
            (row.icon, row.name, row.summary) = (.state(.failed), "Not merged", why)
            // In full, as there may be no room for it in the row.
            row.lines.insert(Line(icon: .state(.failed), text: why), at: 0)
        case .inDoubt(let text)?:
            (row.icon, row.name) = (.state(.warning), text)
        case .merged?, nil:
            stand(&row, known, open, blocks)
        }
        row.opens = !row.lines.isEmpty || known.from != nil || known.read == .failed
        return row
    }

    private static func merged(_ row: OverviewRow, into: String, hasNext: Bool) -> OverviewRow {
        var row = row
        let base = withoutHiddenCharacters(into)
        (row.icon, row.name) = (.badge(.merged), "Merged")
        if !base.isEmpty { row.summary = "Into \(base)" }
        if hasNext {
            row.lines = [Line(icon: .state(.passed), text: "Next pull request", goal: .next)]
        }
        row.opens = hasNext
        return row
    }

    // How it stands when nobody has just tried to merge it.
    private static func stand(
        _ row: inout OverviewRow, _ known: Merge, _ open: [MergeNeed], _ blocks: [MergeNeed]
    ) {
        // What was done last comes first, unless it went well.
        let last = [
            known.isDraft ? known.draftMessage : nil,
            known.update.flatMap { $0.state == .passed ? nil : $0.text },
        ].compactMap { $0.map { Part(sentence($0)) } }
        switch known.read {
        case .loading: row.summary = "Loading"
        case .failed: (row.icon, row.summary) = (.state(.unknown), "Unavailable")
        case .done where known.isDraft:
            (row.icon, row.name) = (.badge(.draft), "Draft")
            row.summary = joined(last + open.map(\.part))
        // It's been made ready for review since.
        case .done where known.needs.contains { $0.about == .draft }: row.summary = "Loading"
        case .done where !blocks.isEmpty:
            (row.icon, row.name) = (.state(.failed), "Merge blocked")
            row.summary = joined(last + blocks.map(\.part))
        // The branch has just been updated, and what was known is about the commit before.
        case .done where known.needs.isEmpty:
            row.summary = known.update.map { Part(sentence($0.text)).text } ?? "Loading"
        case .done where open.isEmpty || known.isNext && open.allSatisfy { $0.state == .unknown }:
            ready(&row, known, last)
        case .done where open.allSatisfy { $0.state == .unknown }:
            row.icon = .state(.unknown)
            row.summary = joined(last + open.map(\.part))
        case .done:
            row.name = "Waiting"
            row.summary = joined(last + open.map(\.part))
        }
    }

    private static func ready(_ row: inout OverviewRow, _ known: Merge, _ last: [Part]) {
        (row.icon, row.name) = (.state(.passed), "Ready to merge")
        // GitHub only says it where the target asks for an approval.
        let approved = known.needs.first { $0.about == .approval && $0.state == .passed }?.part
        let who = approved ?? known.listed.map { Part($0) }
        // It can start with the name of the branch.
        let note = known.note.map {
            Part($0, isName: !known.base.isEmpty && $0.hasPrefix(known.base))
        }
        row.summary = joined(last + [who, note].compactMap(\.self))
    }

    private static func lines(_ known: Merge, _ open: [MergeNeed]) -> [Line] {
        guard known.read == .done else { return [] }
        var lines: [Line] = []
        if known.isDraft, let message = known.draftMessage {
            lines.append(Line(icon: .state(.warning), text: sentence(message)))
        }
        let update: ReviewGoal? = known.canUpdate ? .updateBranch : nil
        if let last = known.update, last.state != .passed {
            lines.append(Line(icon: .state(last.state), text: sentence(last.text), goal: update))
        }
        lines += open.map { need in
            let goal: ReviewGoal? =
                switch need.about {
                case .checks: .checks
                case .changes: known.changes
                case .behind: update
                case .approval, .conversations, .draft, nil: nil
                }
            let hold = need.about == .behind ? known.hold.map(sentence) : nil
            return Line(
                icon: .state(need.state), text: need.text, detail: need.detail ?? hold, goal: goal)
        }
        // It can also be offered where the target doesn't ask for it.
        if known.canUpdate, known.update == nil, !open.contains(where: { $0.about == .behind }) {
            lines.append(
                Line(
                    icon: .branch, text: "Behind \(withoutHiddenCharacters(known.base))",
                    detail: "Not required to merge", goal: update))
        }
        // The target may want these resolved. GitHub doesn't say, so they're neither what blocks
        // the merge nor among what's optional.
        lines += known.needs.filter { $0.about == .conversations }.map {
            Line(icon: .talk, text: $0.text, goal: known.talk)
        }
        let optional = known.needs.filter { $0.isOptional && $0.about != .conversations }
        var met = known.needs.filter { $0.state == .passed }.map(\.part)
        if let last = known.update, last.state == .passed { met.append(Part(sentence(last.text))) }
        lines += [
            known.isDraft ? known.draftNote.map(sentence) : nil,
            joined(optional.map(\.optionalPart) + met),
        ].compactMap(\.self).filter { !$0.isEmpty }.map { Line(text: $0) }
        return lines
    }

    // One of several things in a line. Only the first keeps its capital, unless it starts with a
    // name.
    fileprivate struct Part {
        var text: String
        var isName = false

        init(_ text: String, isName: Bool = false) {
            // Something can come after it.
            self.text = text.hasSuffix("\u{2026}") ? String(text.dropLast()) : text
            self.isName = isName
        }

        var later: String { isName ? text : text.prefix(1).lowercased() + text.dropFirst() }
    }

    // "integration-tests failed, changes requested".
    private static func joined(_ parts: [Part]) -> String {
        parts.enumerated().map { $0.offset == 0 ? $0.element.text : $0.element.later }
            .joined(separator: ", ")
    }

    // A message that's one sentence, without the stop it doesn't need in a row.
    private static func sentence(_ text: String) -> String {
        text.hasSuffix(".") && !text.contains(". ") ? String(text.dropLast()) : text
    }
}

extension MergeNeed {
    // It isn't there yet and has to be.
    fileprivate var isWaitedFor: Bool {
        !isOptional && about != .draft && state != .passed && state != .skipped
    }

    fileprivate var part: OverviewRow.Part {
        // Who approved it belongs to it. The others have their detail in a line of their own.
        let who = about == .approval && state == .passed ? detail : nil
        return OverviewRow.Part(
            who.map { "\(text) \($0.prefix(1).lowercased())\($0.dropFirst())" } ?? text,
            isName: isNamed)
    }

    fileprivate var optionalPart: OverviewRow.Part {
        let says = text.contains("optional") || state == .skipped
        return OverviewRow.Part(says ? text : "\(text) (optional)", isName: isNamed)
    }
}

// MARK: - The new commits

extension OverviewRow {
    package struct Commits: Sendable, Equatable {
        package enum Known: Sendable, Equatable {
            case none
            // There are some, and they're still being compared.
            case loading
            // The branch went back instead, so there are none after all. The row stays where it is.
            case gone
            // They couldn't be. Files says why.
            case failed
            case all(NewCommits)
        }

        package var known: Known
        package var now: Date
        package var zone: TimeZone

        package init(_ known: Known, now: Date, zone: TimeZone = .current) {
            self.known = known
            self.now = now
            self.zone = zone
        }
    }

    // nil: there are none.
    package static func commits(_ commits: Commits) -> OverviewRow? {
        var row = OverviewRow(kind: .commits, icon: .commit, name: "New commits")
        switch commits.known {
        case .none: return nil
        case .loading: row.summary = "Loading"
        case .gone: row.summary = "None"
        case .failed: (row.summary, row.goal) = ("Unavailable", .sinceReview)
        case .all(let new):
            row.name = CommitText.name(new)
            row.summary =
                new.at.map { ShortTime.age($0, now: commits.now, zone: commits.zone) } ?? ""
            row.opens = true
        }
        return row
    }
}

// MARK: - What's been said to you

extension OverviewRow {
    package struct Reply: Sendable, Equatable, Identifiable {
        package var id: String
        package var author: String
        // You'd said something there before.
        package var isAnswer: Bool
        package var at: Date
        package var typed: String
        // nil: it's about the whole pull request.
        package var thread: FullThread?
        // You've written an answer that isn't sent.
        package var isStarted = false
        package var goal: ReviewGoal

        // Both are only worked out for what you see. "refunds.ts:52", and the words on one line.
        package var place: String { thread.flatMap { PRText.talk($0).place } ?? Self.whole }
        package var text: String { PRText.line(PRText.body(typed)) }
        static let whole = "Whole pull request"
    }

    package struct Replies: Sendable, Equatable {
        // The newest first. nil: they haven't been read.
        package var all: [Reply]?
        // What the list says about the newest one, such as "user-b replied", when that isn't among
        // them.
        package var listed: String?
        // When they're from, once they couldn't be read again.
        package var from: String?

        package init() {}
    }

    // nil: there are none.
    package static func replies(_ replies: Replies) -> OverviewRow? {
        var row = OverviewRow(kind: .replies, icon: .talk, name: "")
        row.from = replies.from
        let all = replies.all ?? []
        guard let first = all.first else {
            guard let listed = replies.listed else { return nil }
            row.name = listed.hasSuffix("replied") ? "New reply" : "New comment"
            row.summary = listed
            row.goal = .github
            return row
        }
        let what = all.allSatisfy(\.isAnswer) ? ("reply", "replies") : ("comment", "comments")
        row.name = "\(all.count) new \(all.count == 1 ? what.0 : what.1)"
        var names: [String] = []
        for reply in all where !names.contains(reply.author) { names.append(reply.author) }
        row.summary =
            switch names.count {
            case 1: "From \(first.author)"
            case 2: "From \(first.author) and \(names[1])"
            default: "From \(first.author) and \(names.count - 1) others"
            }
        row.opens = true
        if let listed = replies.listed {
            row.lines = [Line(icon: .talk, text: listed, detail: "On GitHub", goal: .github)]
        }
        return row
    }
}

// MARK: - The agent

extension OverviewRow {
    package struct Huginn: Sendable, Equatable {
        package var work: AgentWork?
        // What its last review came to, with how many of the findings are left to look at.
        package var verdict: Recommendation?
        package var findings = 0
        package var hadFindings = false

        package init(work: AgentWork?) { self.work = work }
    }

    // How it stands, for as long as it needs nothing from you. nil: its card is there, or all there
    // is to say is about the pull request and in the rows above.
    package static func huginn(_ huginn: Huginn) -> OverviewRow? {
        guard let work = huginn.work, work.needsYou == nil,
            work.says.isDisjoint(with: [.conflicts, .comments])
        else { return nil }
        var row = OverviewRow(kind: .huginn, icon: .agent, name: "Huginn")
        row.summary = says(work, huginn)
        row.goal = .findings
        return row
    }

    private static func says(_ work: AgentWork, _ huginn: Huginn) -> String {
        if work.whyOff == AgentText.notRequested { return "Not requested" }
        if work.whyOff == AgentText.checksFailed { return "Waiting for checks" }
        switch work.icon {
        case .running, .waiting: return work.label
        case .commit: return AgentText.newCommitsShort
        case .agent where work.says.contains(.findings):
            let verdict = huginn.verdict.map(RowText.recommendation) ?? AgentText.reviewed
            if huginn.findings > 0 { return "\(verdict), \(AgentText.findings(huginn.findings))" }
            return "\(verdict), \(huginn.hadFindings ? "findings checked" : "no findings")"
        case .agent where work.title == AgentText.session: return "Session open"
        default: return work.title
        }
    }
}
