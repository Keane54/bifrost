// What writing says about itself, as plain values (docs/behaviour/review-window.md, "Writing"):
// where a comment is, who'll see it, why a line can't take one, and what's wrong with a draft.
import BifrostFoundation
import BifrostReviews
import Foundation

// What stands between you and a draft that's safely on disk.
package enum DraftTrouble: Sendable, Equatable {
    // Nobody keeps the drafts now, as Bifrost isn't watching GitHub.
    case off
    case shut(SavedReview.Shut)
    // The last write failed.
    case unsaved
    // It has something only a later Bifrost can read.
    case newer
    // The name of the file from before, which Bifrost couldn't read.
    case movedAside(String)

    // What you'd type would be gone.
    package var stopsTyping: Bool {
        switch self {
        case .off, .shut: true
        case .unsaved, .newer, .movedAside: false
        }
    }

    package var message: String {
        switch self {
        case .off:
            "Bifrost isn\u{2019}t watching GitHub now, so it can\u{2019}t save what you type."
        case .shut(let shut): shut.message
        case .unsaved: "Draft not saved. Copy your comments before you quit Bifrost."
        case .newer: "Part of this draft needs a newer version of Bifrost."
        case .movedAside(let name):
            "Bifrost couldn\u{2019}t read an earlier draft. It\u{2019}s kept as \(name)."
        }
    }
}

package enum WritingText {
    // Who'll see it. It's under every box.
    package static let audience =
        "Everyone who can see this pull request will see it once you submit."
    // The tip of Add to draft on a finding or a note, as it makes a comment out of what only you
    // could see until then.
    package static let addToReviewTip = "Adds it to your draft as a comment. \(audience)"
    package static let editFirstTip = "Change the text before it goes into your draft"

    package enum Refusal: Sendable, Equatable {
        // The lines on the left are those of your last review, and GitHub has no such diff.
        case allChanges
        // The same for how the file was when you viewed it.
        case wholeDiff
        case outside
        case notOpen(PRLifecycle)
        case draft(DraftTrouble)

        package var message: String {
            switch self {
            case .allChanges: "Switch to All changes to write on this line."
            case .wholeDiff: "Show the whole diff to write on this line."
            case .outside:
                "GitHub only takes comments on changed lines and the few lines around them."
            case .notOpen(.merged): "This pull request is merged."
            case .notOpen: "This pull request is closed."
            case .draft(let trouble): trouble.message
            }
        }
    }

    // "App.swift:12\u{2013}15"
    package static func place(_ place: FindingPlace) -> String {
        let name = FileName(place.path).name
        let old = place.side == .left ? " (old)" : ""
        if let start = place.startLine, start != place.line {
            return "\(name):\(start)\u{2013}\(place.line)\(old)"
        }
        return "\(name):\(place.line)\(old)"
    }

    package static func unplaced(_ count: Int, tried: Bool) -> String {
        if !tried {
            return (count == 1 ? "1 comment is" : "\(count) comments are")
                + " on an earlier version"
        }
        return count == 1
            ? "1 comment is on a line that has changed since"
            : "\(count) comments are on lines that have changed since"
    }

    // The button in the toolbar. As long as something waits it says that it isn't sent, also after
    // you've closed the sheet in the middle.
    package static func submit(_ saved: SavedReview, isOwn: Bool) -> String {
        if let count = saved.submissionCount { return count.text }
        let title = isOwn ? "Submit comments\u{2026}" : "Submit review\u{2026}"
        let waiting = saved.draft.finishedCount + saved.draft.resolves.count
        if waiting > 0 { return "\(title) \u{00b7} \(waiting) not sent" }
        let open = saved.draft.unfinishedCount
        return open > 0 ? "\(title) \u{00b7} \(open) unfinished" : title
    }

    // The text with the lines in it as a suggestion, for you to change. Lines with a fence of their
    // own get a longer one round them.
    package static func suggesting(_ lines: String, after text: String) -> String {
        let longest = lines.matches(of: /`{3,}/).map { $0.output.count }.max() ?? 2
        let fence = String(repeating: "`", count: longest + 1)
        let before = text.isEmpty ? "" : text.hasSuffix("\n") ? text : text + "\n"
        return "\(before)\(fence)suggestion\n\(lines)\n\(fence)"
    }
}

// Which card of the code it is, as its ID says.
package enum WritingCardID: Hashable, Sendable {
    case note(UUID)
    case privateNote(UUID)
    case conversation(NodeID)
    case finding(String)
    case refusal
    case explain(UUID)

    package var text: String {
        switch self {
        case .note(let id): "note:\(id.uuidString)"
        case .privateNote(let id): "private:\(id.uuidString)"
        case .conversation(let id): "conversation:\(id.text)"
        case .finding(let id): "finding:\(id)"
        case .refusal: "refusal"
        case .explain(let id): "explain:\(id.uuidString)"
        }
    }

    package init?(_ text: String) {
        if text == Self.refusal.text {
            self = .refusal
        } else if text.hasPrefix("note:"), let id = UUID(uuidString: String(text.dropFirst(5))) {
            self = .note(id)
        } else if text.hasPrefix("private:"), let id = UUID(uuidString: String(text.dropFirst(8))) {
            self = .privateNote(id)
        } else if text.hasPrefix("explain:"), let id = UUID(uuidString: String(text.dropFirst(8))) {
            self = .explain(id)
        } else if text.hasPrefix("conversation:"), let id = NodeID(String(text.dropFirst(13))) {
            self = .conversation(id)
        } else if text.hasPrefix("finding:") {
            self = .finding(String(text.dropFirst(8)))
        } else {
            return nil
        }
    }
}
