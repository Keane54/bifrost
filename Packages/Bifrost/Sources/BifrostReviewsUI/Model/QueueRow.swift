// What a row of the list and of the table of all pull requests says, as plain data
// (docs/behaviour/review-window.md, "The list"). Only what's drawn is in here, so a row isn't made
// again for a second that changes no word of it.
import BifrostFoundation
import BifrostReviews
import Foundation

package struct QueueRow: Hashable, Sendable {
    package struct Reason: Hashable, Sendable {
        // strong: all there is to say about it, as its heading says the rest. ready and agent are
        // only for the list.
        package enum Tone: Hashable, Sendable { case plain, strong, new, bad, ready, agent }

        package var text: String
        package var tone: Tone
    }

    // The one reason the list has room for, in as few words as there are for it.
    package struct Lead: Hashable, Sendable {
        package var text: String
        package var tone: Reason.Tone
        package var icon: PRReason.Icon
    }

    // What you've written and haven't sent, and a submission that isn't done.
    package struct Unsent: Hashable, Sendable {
        // The number Submit says. What isn't finished doesn't go, so only the tooltip has it.
        package var ready: Int
        package var unfinished: Int
        // "2 sent \u{00b7} 1 not confirmed", as the button says it.
        package var submission: String?

        package init?(_ saved: SavedReview) {
            ready = saved.draft.readyCount
            unfinished = saved.draft.unfinishedCount
            submission = saved.submissionCount?.text
            if ready + unfinished == 0, submission == nil { return nil }
        }

        package var tip: String {
            [
                submission,
                ready > 0 ? "\(ready) in your draft, not sent" : nil,
                unfinished > 0 ? "\(unfinished) unfinished" : nil,
            ].compactMap(\.self).joined(separator: ", ")
        }
    }

    package var step: String?
    package var badge: PRBadge
    // The small heading of Waiting it's under. The mark is there, so the row has none.
    package var wait: String?
    // The step is about something broken.
    package var isBad: Bool
    // Nothing's in the way of it.
    package var isReady: Bool
    package var title: String
    // All of them, for the table.
    package var reasons: [Reason]
    package var lead: Lead?
    // What the step says already, so the table doesn't. The list has no step.
    private var asked: [String]
    // Empty for your own, except in Drafts, where they're beside somebody else's.
    package var author: String
    package var repo: String
    package var number: String
    package var size: PRQueueRow.Size?
    package var age: String
    package var isNew: Bool
    package var isWorking: Bool
    package var isYours: Bool
    package var isOpen: Bool
    package var unsent: Unsent?

    package init(
        _ row: PRQueueRow, isOpen: Bool, unsent: Unsent? = nil, newCommits: NewCommits? = nil,
        now: Date, zone: TimeZone
    ) {
        step = row.step?.title
        badge = PRBadge(row.state, isDraft: row.isDraft)
        isBad = row.reason.isBad
        isReady = row.group == .readyToMerge
        title = row.title
        // With somebody else's, a failed check is only yours to know while it's your move.
        let isQuiet = !row.group.isYourMove && !row.isYours
        wait = row.group == .waiting ? row.wait?.title : nil
        let waitsFor = row.waitsFor.map { [Reason(text: $0, tone: .strong)] } ?? []
        reasons =
            wait != nil
            ? waitsFor
            : row.said.map { reason in
            // How many there are is only known while it's open.
            if reason.about == .commits, let newCommits {
                return Reason(text: CommitText.name(newCommits), tone: .new)
            }
            let isNew = reason.isNew || reason.about == .commits && row.isNew
            return Reason(
                text: reason.text, tone: reason.isBad && !isQuiet ? .bad : isNew ? .new : .plain)
        }
        lead = row.lead.map { reason in
            Lead(
                text: Self.short(reason, newCommits),
                tone: Self.tone(reason, isQuiet: isQuiet, isYours: row.isYours),
                icon: reason.icon)
        }
        asked = wait == nil ? ([row.reason] + row.others).filter(\.isSaid).map(\.text) : []
        author = !row.isYours ? row.author : row.group == .drafts ? "You" : ""
        repo = row.id.repo.name
        number = "#\(row.id.number)"
        size = row.size
        age = row.since.map { ShortTime.age($0, now: now, zone: zone) } ?? ""
        isNew = row.isNew
        isWorking = row.isWorking
        isYours = row.isYours
        self.isOpen = isOpen
        self.unsent = unsent
    }

    private static func short(_ reason: PRReason, _ newCommits: NewCommits?) -> String {
        if reason.about == .commits, let newCommits {
            if newCommits.isReplaced { return "Commits replaced" }
            if newCommits.count != nil { return CommitText.name(newCommits) }
        }
        return reason.short ?? reason.text
    }

    private static func tone(_ reason: PRReason, isQuiet: Bool, isYours: Bool) -> Reason.Tone {
        switch reason.icon {
        case .commits: .new
        case .fix, .agent: .agent
        case .approved: isYours ? .ready : .plain
        case .failed where !isQuiet: .bad
        default: reason.isBad && !isQuiet ? .bad : reason.isNew ? .new : .plain
        }
    }

    package var why: String { reasons.map(\.text).joined(separator: " \u{00b7} ") }

    // What the icon says, unless the words do too.
    private var status: String {
        badge == .open || reasons.contains { $0.text == badge.title } ? "" : badge.title
    }

    // Everything the row can cut off.
    package var tip: String {
        ([title, status, wait ?? "", why] + asked
            + [author, "\(repo) \(number)", unsent?.tip ?? ""])
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }

    // What VoiceOver reads: "New. Review. Fix VAT on gift cards. 4 checks failed. …"
    package var spoken: String {
        [
            isNew ? "New" : "", step ?? "", title, status, wait ?? "",
            reasons.map(\.text).joined(separator: ", "),
            isYours ? "Yours" : author, "\(repo) \(number)", age, unsent?.tip ?? "",
            isWorking ? "Huginn working" : "",
        ].filter { !$0.isEmpty }.joined(separator: ". ")
    }
}

// The columns of the table of all pull requests, for its width.
package struct TableColumns: Hashable, Sendable {
    package static let step = 70.0
    package static let gap = 14.0
    // The state of the pull request, in front of its title.
    package static let badge = 14.0 + 8
    package static let left = 22.0
    package static let right = 20.0
    package static let repo = 152.0
    package static let author = 100.0
    package static let size = 88.0
    package static let age = 48.0

    package let title: Double
    package let reasons: Double
    // A narrow window has no room for who and how much.
    package let hasAuthorAndSize: Bool

    package init(width: Double) {
        hasAuthorAndSize = width >= 1150
        let fixed =
            Self.left + Self.right + Self.step + Self.badge + Self.repo + Self.age
            + (hasAuthorAndSize ? Self.author + Self.size + Self.gap * 6 : Self.gap * 4)
        let rest = max(0, width - fixed)
        reasons = max(min(150, rest / 2), (rest / 2.3).rounded(.down))
        title = rest - reasons
    }
}

// Which panels show beside the code, for the width of the window. What you've chosen is never
// changed by it, so everything's back once there's room or you've stopped reading.
package struct PanelRoom: Equatable, Sendable {
    package enum Page: Sendable { case code, codeSideBySide, fix, other }

    // How wide each is until you drag its edge, on a laptop and in a large window.
    package static let lists = [320.0, 352.0]
    // What the list was until 2.2. macOS remembers those, and nobody chose them.
    package static let oldLists = [356.0, 384.0]
    package static let fileLists = [248.0, 272.0]
    package static let list = lists[0]
    package static let files = fileLists[0]
    package static let notes = 312.0

    package static func usual(_ window: Double) -> (list: Double, files: Double) {
        let size = window < 1600 ? 0 : 1
        return (lists[size], fileLists[size])
    }

    package var list: Bool
    package var files: Bool
    package var notes: Bool

    // What the middle keeps, whatever's beside it.
    package static func least(_ page: Page) -> Double {
        switch page {
        case .code: 600
        case .codeSideBySide: 1040
        case .fix: 620
        case .other: 540
        }
    }

    // wants: what you've chosen. reading: "." is on, so all three are away. pinned: the ones you've
    // asked for while there was no room for them, which stay. session: what the session has at the
    // side.
    package init(
        wants: PanelRoom, page: Page, reading: Bool, pinned: PanelRoom, width: Double,
        listWidth: Double, filesWidth: Double, notesWidth: Double, session: Double = 0
    ) {
        let isCode = page == .code || page == .codeSideBySide
        list = wants.list && !reading
        files = wants.files && isCode && !reading
        notes = wants.notes && isCode && !reading
        let least = Self.least(page)
        func room() -> Double {
            width - session - (list ? listWidth : 0) - (files ? filesWidth : 0)
                - (notes ? notesWidth : 0)
        }
        let isShared = isCode || page == .fix || session > 0
        if room() < least, list, !pinned.list, isShared { list = false }
        if room() < least, files, !pinned.files { files = false }
        // The files are hidden with the code anyway, so elsewhere they keep what you chose.
        if !isCode { files = wants.files }
    }

    package init(list: Bool, files: Bool, notes: Bool) {
        self.list = list
        self.files = files
        self.notes = notes
    }
}
