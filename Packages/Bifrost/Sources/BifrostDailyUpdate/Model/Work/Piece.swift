import BifrostFoundation
import Foundation

// A piece of work and what's known about it (docs/behaviour/daily-update.md, "Pieces of work").
// The same work in commits, a pull request and a ticket is one piece. Five facts say how far it
// got, each by itself: a merge says nothing about a release, and a ticket that's Done says nothing
// about a merge.

// Milliseconds since 1970 in the file, as every other time of the state.
package struct Stamp: Sendable, Hashable, Comparable, Codable {
    package var date: Date

    package init(_ date: Date) { self.date = date }

    package static func < (left: Stamp, right: Stamp) -> Bool { left.date < right.date }

    package init(from decoder: any Decoder) throws {
        let number = try decoder.singleValueContainer().decode(Double.self)
        guard abs(number) <= Stamps.limit else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "Not a time."))
        }
        date = Stamps.date(number)
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(Stamps.milliseconds(date))
    }
}

// Not known is never a no.
package enum FactState: String, Sendable, Codable {
    case yes, no, unknown

    // The state of several parts together: yes only when each is, and no as soon as one is.
    package static func all(_ states: [FactState]) -> FactState {
        if states.contains(.no) { return .no }
        return states.isEmpty || states.contains(.unknown) ? .unknown : .yes
    }
}

package struct Fact: Sendable, Equatable, Codable {
    package var state: FactState
    // Where it comes from, for the evidence: "PR #91", "release 4.2", "your board".
    package var source: String?
    // When it happened, or when Bifrost looked.
    package var at: Stamp?

    package init(_ state: FactState, _ source: String? = nil, at: Date? = nil) {
        self.state = state
        self.source = source
        self.at = at.map(Stamp.init)
    }

    package static let unknown = Fact(.unknown)
}

package enum FactName: String, Sendable, Codable, CaseIterable {
    case implemented, inReview = "in_review", reviewed, merged, released, confirmed
}

package struct Facts: Sendable, Equatable, Codable {
    package var implemented = Fact.unknown
    package var inReview = Fact.unknown
    package var reviewed = Fact.unknown
    package var merged = Fact.unknown
    package var released = Fact.unknown
    package var confirmed = Fact.unknown

    package init() {}

    package subscript(_ name: FactName) -> Fact {
        switch name {
        case .implemented: implemented
        case .inReview: inReview
        case .reviewed: reviewed
        case .merged: merged
        case .released: released
        case .confirmed: confirmed
        }
    }
}

// What's new since the last update.
package enum News: String, Sendable, Codable {
    case newWork = "new_work"
    case inReview = "in_review"
    case reviewed, merged, released, confirmed, criterion, blocked, unblocked
    case yourReview = "your_review"

    init?(_ fact: FactName) {
        switch fact {
        case .implemented: return nil
        case .inReview: self = .inReview
        case .reviewed: self = .reviewed
        case .merged: self = .merged
        case .released: self = .released
        case .confirmed: self = .confirmed
        }
    }
}

// Something with parts, some of them done. left is nil when nobody said what's left, and empty
// only when nothing is.
package struct WorkProgress: Sendable, Equatable, Codable {
    package var done: Int
    package var total: Int
    package var left: [String]?

    package init(done: Int, total: Int, left: [String]?) {
        self.done = done
        self.total = total
        self.left = left
    }

    package var isComplete: Bool { total > 0 && done >= total }
}

package struct WorkMilestone: Sendable, Equatable, Codable {
    package var name: String
    package var why: String?
    package var progress: WorkProgress?

    package init(name: String, why: String? = nil, progress: WorkProgress? = nil) {
        self.name = name
        self.why = why
        self.progress = progress
    }
}

package struct PieceLink: Sendable, Hashable, Codable {
    package var label: String
    package var url: String

    package init(label: String, url: String) {
        self.label = label
        self.url = url
    }
}

// A merge that a later release may hold.
package struct PieceMerge: Sendable, Hashable, Codable {
    package var repo: String
    package var commit: String
    package var at: Stamp

    package init(repo: String, commit: String, at: Date) {
        self.repo = repo
        self.commit = commit
        self.at = Stamp(at)
    }
}

package struct Piece: Sendable, Equatable, Codable, Identifiable {
    package enum Kind: String, Sendable, Codable {
        // The user's own work, somebody else's work they reviewed, and what they typed in.
        case work, review, said
    }

    // Every name the work goes by: its ticket, its pull requests, its branches. The first one is
    // the piece's ID. Tomorrow's piece is the same one when they share a key.
    package var keys: [String]
    package var kind: Kind
    // nil when the writer has to choose by the descriptions.
    package var area: String?
    // The texts are clean already (Scrub), so what's kept is what's sent.
    package var what: String
    package var why: String?
    package var said: String?
    package var milestone: WorkMilestone?
    package var facts = Facts()
    package var pushed = FactState.unknown
    package var changedSinceApproval = false
    package var toldBefore = 0
    package var news: [News] = []
    package var criteria: WorkProgress?
    package var state: String?
    package var shared = false
    package var blockedBy: String?
    package var next: String?
    package var yourReview: String?
    package var commits: [String] = []
    // The rest never leaves the Mac.
    package var links: [PieceLink] = []
    package var patches: [String] = []
    package var merges: [PieceMerge] = []
    // The newest thing that happened to it.
    package var at: Stamp?

    package var id: String { keys.first ?? what }

    package init(keys: [String], kind: Kind, area: String? = nil, what: String) {
        self.keys = keys
        self.kind = kind
        self.area = area
        self.what = what
    }

    // There's a commit or a pull request in it, and not only a ticket.
    var hasCode: Bool {
        keys.contains { key in ["pr:", "branch:", "commits:"].contains { key.hasPrefix($0) } }
    }

    package func isSame(as other: Piece) -> Bool {
        kind == other.kind && !Set(keys).isDisjoint(with: other.keys)
    }

    // The board says that somebody's testing it, or is about to. Every board has its own names, so
    // one that isn't in the list is just not known.
    package var isInTest: Bool {
        guard facts.confirmed.state != .yes, let state = state?.lowercased() else { return false }
        return state.firstMatch(of: /\b(?:qa|uat|test|testing|verify|verifying|verification)\b/)
            != nil && state.firstMatch(of: /\b(?:passed|failed|done|complete|completed)\b/) == nil
    }

    // What an item of an older Bifrost shows.
    var item: DailyItem {
        let link = links.first
        return DailyItem(
            kind: link?.label.contains("#") == true ? .pr : .ticket, id: link?.label ?? "",
            title: what, to: state, url: link?.url)
    }

    // Nothing more is to come: it's confirmed or released.
    package var hasEnded: Bool {
        kind != .work || facts.confirmed.state == .yes || facts.released.state == .yes
    }
}

// A piece as an update told it, so tomorrow's only says what's new.
package struct Covered: Sendable, Equatable, Codable {
    package var area: String
    // The time of the send, as lastSent has it, so an Undo finds what it covered.
    package var sent: Stamp
    // False for a piece that was listed beside the draft and not in it.
    package var told: Bool
    package var piece: Piece

    package init(area: String, sent: Date, told: Bool, piece: Piece) {
        self.area = area
        self.sent = Stamp(sent)
        self.told = told
        self.piece = piece
    }

    // Finished work is kept for 30 days, and work that never got an end for 90.
    static let keptAfterEnd: TimeInterval = 30 * 86400
    static let keptOpen: TimeInterval = 90 * 86400

    func isKept(at now: Date) -> Bool {
        now.timeIntervalSince(sent.date) < (piece.hasEnded ? Self.keptAfterEnd : Self.keptOpen)
    }
}
