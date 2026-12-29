// The list of pull requests in the review window (docs/behaviour/review-window.md, "The list").
// Each pull request is in it once, in the first group that fits, with the reason it's there.
import BifrostFoundation
import Foundation

package enum PRGroup: Sendable, CaseIterable {
    // forReview is what others ask of you, and needsAttention what your own ones want from you.
    // drafts wait for their author, and none of them needs you yet.
    case forReview, needsAttention, readyToMerge, waiting, drafts, reviewed, snoozed, merged, closed

    package var title: String {
        switch self {
        case .forReview: "For review"
        case .needsAttention: RowText.requiresAttention
        case .readyToMerge: "Ready to merge"
        case .waiting: "Waiting"
        case .drafts: "Drafts"
        case .reviewed: "Reviewed"
        case .snoozed: "Snoozed"
        case .merged: "Merged"
        case .closed: "Closed"
        }
    }

    // GitHub is done with it, and only Bifrost still lists it.
    package var hasEnded: Bool { self == .merged || self == .closed }
    package var startsFolded: Bool { self == .drafts || self == .snoozed || hasEnded }
    // It's your move. The rows of these start with what to do.
    package var isYourMove: Bool {
        self == .forReview || self == .needsAttention || self == .readyToMerge
    }
}

// What one in Waiting waits for, in the order of the small groups there.
package enum PRWait: Int, Sendable, CaseIterable {
    case review, changes, checks, conflicts, blocked

    package var title: String {
        switch self {
        case .review: "Awaiting review"
        case .changes: "Changes requested"
        case .checks: "Checks running"
        case .conflicts: "Checking for conflicts"
        case .blocked: "Blocked on GitHub"
        }
    }
}

// What you'd do next, in a word.
package enum PRStep: Sendable, Hashable {
    case review, reReview, reply, fix, resolve, update, push, merge, view

    package var title: String {
        switch self {
        case .review: "Review"
        case .reReview: "Re-review"
        case .reply: "Reply"
        case .fix: "Fix"
        case .resolve: "Resolve"
        case .update: "Update"
        case .push: "Push"
        case .merge: "Merge"
        case .view: "View"
        }
    }
}

// Why a pull request is where it is, and since when, if that's known.
package struct PRReason: Sendable, Hashable {
    // What Overview has more to say about than the row does.
    package enum About: Sendable, Hashable {
        case words, changes, checks, fixes, replies, ticketEdits, findings, commits, questions
        case input
        // Conversations that the poll didn't read. The window reads them all.
        case more
    }

    // What the list puts in front of it.
    package enum Icon: Sendable, Hashable {
        // branch is for a conflict and for being behind, and state is the pull request's own icon.
        case failed, branch, commits, talk, fix, agent, approved, person, running, clock, state
    }

    package var text: String
    // For the list, where there's less room: "1 check failed" without its name.
    package var short: String?
    package var at: Date?
    package var step: PRStep
    // Something's broken: a conflict, or a failed check.
    package var isBad: Bool
    // The step says it already, so the row doesn't say it again.
    package var isSaid: Bool
    // It's from after the last time you had the pull request open.
    package var isNew = false
    package var about: About?
    package var icon: Icon
    // When you last had the pull request open, on the ones that can be new.
    package var seen: Date?

    // icon: only when what it's about doesn't say which one.
    package init(
        _ text: String, at: Date? = nil, step: PRStep = .view, isBad: Bool = false,
        isSaid: Bool = false, about: About? = nil, icon: Icon? = nil
    ) {
        self.about = about
        self.icon = icon ?? Self.icon(about)
        self.text = text
        self.at = at
        self.step = step
        self.isBad = isBad
        self.isSaid = isSaid
    }

    private static func icon(_ about: About?) -> Icon {
        switch about {
        case .changes, .checks: .failed
        case .commits: .commits
        case .words, .more: .talk
        case .fixes: .fix
        case .replies, .ticketEdits, .findings, .questions, .input: .agent
        case nil: .clock
        }
    }

    // "Review requested · 40m ago".
    package func line(now: Date, zone: TimeZone = .current) -> String {
        guard let at else { return text }
        return "\(text) \u{00b7} \(ShortTime.text(at, now: now, zone: zone))"
    }
}

package struct PRQueueRow: Sendable, Hashable, Identifiable {
    package enum Mark: Sendable, Hashable {
        case failed, running, passed
    }

    package struct Size: Sendable, Hashable {
        package var added: Int
        package var removed: Int
        // nil: GitHub didn't say.
        package var files: Int?

        package init(added: Int, removed: Int, files: Int? = nil) {
            self.added = added
            self.removed = removed
            self.files = files
        }
    }

    // What GitHub said about it for the list. While that's the same, what was read of the whole
    // pull request before is still worth showing.
    package struct Stamp: Sendable, Hashable {
        package var updatedAt: Date?
        package var head: String?
        package var checks: CIState?
        package var mergeable: Mergeable?

        package init(
            updatedAt: Date? = nil, head: String? = nil, checks: CIState? = nil,
            mergeable: Mergeable? = nil
        ) {
            self.updatedAt = updatedAt
            self.head = head
            self.checks = checks
            self.mergeable = mergeable
        }
    }

    // What the row's own menu offers, apart from opening it on GitHub.
    package enum Action: Sendable, Hashable {
        case review, fullReview, cancelReview, snooze, endSnooze, clear
    }

    package var id: PRKey
    package var group: PRGroup
    package var title: String
    // Empty when Bifrost doesn't know it. The row says "You" for your own.
    package var author: String
    package var isYours: Bool
    // It isn't ready for review yet.
    package var isDraft: Bool
    // Only one in Closed isn't open.
    package var state = PRLifecycle.open
    package var reason: PRReason
    // The other reasons it needs you, for the tooltip.
    package var others: [PRReason]
    // Only in Waiting: the small group it's in, and what the heading of that doesn't say, such as
    // who was asked.
    package var wait: PRWait?
    package var waitsFor: String?
    // nil: nobody knows, or it has no checks.
    package var mark: Mark?
    // An agent is on it. It stays in its group, as whose move it is hasn't changed.
    package var isWorking: Bool
    // Its reason is newer than the last time you had it open.
    package var isNew: Bool
    package var actions: [Action]
    // How many lines it adds and takes out, and in how many files. nil: Bifrost doesn't know it.
    package var size: Size?
    package var stamp: Stamp?
    // Its part of the group: what asks you by name, then your team, then what others have approved.
    package var part = 0

    package init(
        id: PRKey, group: PRGroup, title: String, author: String = "", isYours: Bool = false,
        isDraft: Bool = false, reason: PRReason, others: [PRReason] = [], mark: Mark? = nil,
        isWorking: Bool = false, isNew: Bool = false, actions: [Action] = []
    ) {
        self.id = id
        self.group = group
        self.title = title
        self.author = author
        self.isYours = isYours
        self.isDraft = isDraft
        self.reason = reason
        self.others = others
        self.mark = mark
        self.isWorking = isWorking
        self.isNew = isNew
        self.actions = actions
    }

    // nil when it isn't your move.
    package var step: PRStep? { group.isYourMove ? reason.step : nil }

    // Since when it's been where it is, as far as anybody knows.
    package var since: Date? { ([reason] + others).lazy.compactMap(\.at).first }

    // Whether it comes before the other one of its group. Where it's your move the longest wait
    // comes first, and in the others the newest. One with no known time is the last of its part.
    package func isBefore(_ other: PRQueueRow) -> Bool {
        let (place, others) = (wait?.rawValue ?? -1, other.wait?.rawValue ?? -1)
        if place != others { return place < others }
        if part != other.part { return part < other.part }
        guard since != other.since else { return id < other.id }
        guard let one = since, let two = other.since else { return since != nil }
        return group.isYourMove ? one < two : one > two
    }

    // The reasons as the row says them: what's broken first, and nothing the step says already.
    // A draft says so where the row starts with a step, as it has no mark there.
    package var said: [PRReason] {
        let said = unsaid
        func extra(_ text: String, _ icon: PRReason.Icon, _ isOn: Bool) -> [PRReason] {
            isOn && !said.contains { $0.text == text } ? [PRReason(text, icon: icon)] : []
        }
        return said.filter(\.isBad) + extra("Draft", .state, isDraft && step != nil)
            + said.filter { !$0.isBad }
            + extra("Checks running", .running, group.isYourMove && mark == .running)
    }

    private var unsaid: [PRReason] { ([reason] + others).filter { !$0.isSaid } }

    // The one reason the list has room for: what brings somebody else's back to you, then what's
    // broken, then the first one. In Waiting it's what it waits for. nil: the group says it
    // already. One with no author to name always says something, so the last line of a row is never
    // empty.
    package var lead: PRReason? {
        if group == .waiting { return reason }
        return back ?? unsaid.first(where: \.isBad) ?? unsaid.first ?? said.first
            ?? (isYours || author.isEmpty ? reason : nil)
    }

    // A question from Huginn, being asked again, and then new commits. The step says the second one
    // in the table, and the list has no steps.
    private var back: PRReason? {
        guard group == .forReview else { return nil }
        let all = [reason] + others
        return all.first { $0.about == .input } ?? all.first { $0.isSaid && $0.step == .reReview }
            ?? all.first { $0.about == .commits }
    }
}

package struct PRQueue: Sendable, Equatable {
    package struct Group: Sendable, Equatable {
        package var id: PRGroup
        package var rows: [PRQueueRow]
        // How many there are now and how many of those are new, also while the rows are held.
        package var count: Int
        package var new: Int
        // The same count for the small groups of Waiting.
        package var waits: [PRWait: Int]

        init(_ id: PRGroup, _ rows: [PRQueueRow]) {
            self.id = id
            self.rows = rows
            count = rows.count
            new = rows.count(where: \.isNew)
            waits = rows.reduce(into: [:]) { counts, row in
                if let wait = row.wait { counts[wait, default: 0] += 1 }
            }
        }
    }

    // All of them, in their order, the empty ones too.
    package private(set) var groups: [Group]
    // GitHub gave a part of the list, so a count is "at least".
    package var isPart: Bool

    package init(_ rows: [PRQueueRow] = [], isPart: Bool = false) {
        groups = PRGroup.allCases.map { group in
            Group(group, rows.filter { $0.group == group }.sorted { $0.isBefore($1) })
        }
        self.isPart = isPart
    }

    package var rows: [PRQueueRow] { groups.flatMap(\.rows) }

    package subscript(_ pr: PRKey) -> PRQueueRow? { rows.first { $0.id == pr } }

    // The first one that's waiting for you, for a window with nothing open yet.
    package var first: PRQueueRow? {
        rows.first { $0.group == .forReview || $0.group == .needsAttention }
    }

    // The number beside a heading. The ended ones are Bifrost's own list, which is always whole.
    package func count(_ group: Group) -> String {
        isPart && !group.id.hasEnded ? "\(group.count)+" : "\(group.count)"
    }

    package func count(_ wait: PRWait) -> String {
        "\(groups.lazy.compactMap { $0.waits[wait] }.first ?? 0)\(isPart ? "+" : "")"
    }

    // The rows as they were shown, with the words of now. No row comes or goes, as either would
    // move the others under the pointer.
    package func holding(_ shown: PRQueue) -> PRQueue {
        guard !shown.rows.isEmpty else { return self }
        let now = Dictionary(rows.map { ($0.id, $0) }) { first, _ in first }
        var held = self
        for (index, group) in shown.groups.enumerated() {
            held.groups[index].rows = group.rows.map { row in
                guard var new = now[row.id] else { return row }
                // It stays under the small heading it was under as well.
                new.wait = row.wait
                return new
            }
        }
        return held
    }

    package struct Repo: Sendable, Hashable {
        package var name: RepoName
        // With its owner only where two of them would look the same.
        package var title: String
        package var count: Int
    }

    // The repositories in the list, by name.
    package var repos: [Repo] {
        let counts = Dictionary(grouping: rows, by: \.id.repo).mapValues(\.count)
        let names = Dictionary(grouping: counts.keys) { $0.name.lowercased() }
        return counts.keys.sorted { ($0.name.lowercased(), $0) < ($1.name.lowercased(), $1) }.map {
            let isAlone = names[$0.name.lowercased()]?.count == 1
            return Repo(name: $0, title: isAlone ? $0.name : "\($0)", count: counts[$0] ?? 0)
        }
    }

    // Only the ones of a repository, or only the new ones. The one that's open stays, or it would
    // go the moment you've looked at it.
    package func only(repo: RepoName?, isNew: Bool, keeping open: PRKey? = nil) -> PRQueue {
        guard repo != nil || isNew else { return self }
        var found = self
        found.groups = groups.map { group in
            Group(
                group.id,
                group.rows.filter {
                    (repo == nil || $0.id.repo == repo) && (!isNew || $0.isNew || $0.id == open)
                })
        }
        return found
    }

    // The rows with every word of the text in their title, author, repository, number or reasons.
    package func matching(_ text: String) -> PRQueue {
        let words = text.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty else { return self }
        var found = self
        found.groups = groups.map { group in
            Group(
                group.id,
                group.rows.filter { row in
                    let who = row.isYours ? "You \(row.author)" : row.author
                    let why = ([row.reason] + row.others).map(\.text).joined(separator: " ")
                    let waits = "\(row.wait?.title ?? "") \(row.waitsFor ?? "")"
                    let step = row.step?.title ?? ""
                    let all = "\(row.id.text) \(row.title) \(who) \(step) \(why) \(waits)"
                    return words.allSatisfy { all.localizedCaseInsensitiveContains($0) }
                })
        }
        return found
    }
}
