// What the review window does at a key or from its menu (docs/behaviour/review-window.md, "Keys"),
// as plain data. No command here approves, requests changes, resolves or merges: those are buttons.
// Submit, Request Review and Update Branch only open their sheets.
import BifrostKeyboard

public enum ReviewCommand: Sendable, Hashable, CaseIterable {
    case overview, feedback, files, checks
    case pullRequests, allPullRequests, fileList, notes, codeOnly
    case previousPullRequest, nextPullRequest, search, refresh
    case previousFile, nextFile, previousStop, nextStop, previousChange, nextChange
    case viewed, toggleViewed, hideViewed
    case sinceReview, previousCommit, nextCommit, sideBySide
    case find, nextMatch, previousMatch
    case comment, note, explain, reply, submit, requestReview
    case updateBranch, openOnGitHub, shortcuts

    package var title: String {
        switch self {
        case .overview: "Overview"
        case .feedback: "Feedback"
        case .files: "Files"
        case .checks: "Checks"
        case .pullRequests: "Pull Request List"
        case .allPullRequests: "All Pull Requests"
        case .fileList: "File List"
        case .notes: "Conversations and Notes"
        case .codeOnly: "Only the Code"
        case .previousPullRequest: "Previous Pull Request"
        case .nextPullRequest: "Next Pull Request"
        case .search: "Search Pull Requests"
        case .refresh: "Refresh"
        case .previousFile: "Previous File"
        case .nextFile: "Next File"
        case .previousStop: "Previous Conversation or Finding"
        case .nextStop: "Next Conversation or Finding"
        case .previousChange: "Previous Change"
        case .nextChange: "Next Change"
        case .viewed: "Mark as Viewed and Continue"
        case .toggleViewed: "Viewed"
        case .hideViewed: "Hide Viewed Files"
        case .sinceReview: "Since Your Review"
        case .previousCommit: "Previous Commit"
        case .nextCommit: "Next Commit"
        case .sideBySide: "Side by Side"
        case .find: "Find in Changes"
        case .nextMatch: "Find Next"
        case .previousMatch: "Find Previous"
        case .comment: "Comment"
        case .note: "Add Note"
        case .explain: "Explain"
        case .reply: "Reply"
        case .submit: "Submit"
        case .requestReview: "Request Review"
        case .updateBranch: "Update Branch"
        case .openOnGitHub: "Open on GitHub"
        case .shortcuts: "Keyboard Shortcuts"
        }
    }

    // The key, as it's typed. Refresh has none, as Bifrost looks by itself, and the others without
    // one here have a key with a modifier.
    package var key: Character? {
        switch self {
        case .overview: "1"
        case .feedback: "2"
        case .files: "3"
        case .checks: "4"
        case .pullRequests: "q"
        case .allPullRequests: "0"
        case .fileList: "f"
        case .notes: "p"
        case .codeOnly: "."
        case .previousPullRequest: "["
        case .nextPullRequest: "]"
        case .search: "/"
        case .previousFile: "k"
        case .nextFile: "j"
        case .nextStop: "m"
        case .viewed: "v"
        case .hideViewed: "h"
        case .sinceReview: "s"
        // The keys of the pull requests with Shift.
        case .previousCommit: "{"
        case .nextCommit: "}"
        case .sideBySide: "u"
        case .refresh, .previousStop, .previousChange, .nextChange, .toggleViewed, .find,
            .nextMatch, .previousMatch, .submit, .requestReview, .updateBranch:
            nil
        case .comment: "c"
        case .note: "n"
        case .explain: "e"
        case .reply: "r"
        case .openOnGitHub: "o"
        case .shortcuts: "?"
        }
    }

    // The key with Cmd, which the menu bar can take, as it's never text.
    package var chord: Chord? {
        switch self {
        case .find: Chord(.command, key: .character("F"))
        case .nextMatch: Chord(.command, key: .character("G"))
        case .previousMatch: Chord([.command, .shift], key: .character("G"))
        case .submit: Chord([.command, .shift], key: .named(.enter))
        default: nil
        }
    }

    // The key as the list of shortcuts shows it.
    package var keyText: String? {
        switch self {
        case .previousChange: "\u{2325}\u{2191}"
        case .nextChange: "\u{2325}\u{2193}"
        case .previousStop: "\u{21e7}M"
        case .toggleViewed: "\u{21e7}V"
        case .find: "\u{2318}F"
        case .nextMatch: "\u{2318}G"
        case .previousMatch: "\u{21e7}\u{2318}G"
        case .submit: "\u{21e7}\u{2318}\u{21a9}"
        default: key.map { String($0).uppercased() }
        }
    }

    // It's about the files, so it only acts while they show. The keys that go from one file to the
    // next also go through the conversations of Feedback.
    package var isOfFiles: Bool {
        switch self {
        case .previousFile, .nextFile, .previousChange, .nextChange, .viewed, .toggleViewed,
            .hideViewed, .sinceReview, .previousCommit, .nextCommit, .sideBySide, .find,
            .nextMatch, .previousMatch, .comment, .note, .explain, .reply:
            true
        default: false
        }
    }

    // It belongs to the whole comparison, so it does nothing to a commit by itself but say so.
    package var isOfWhole: Bool {
        switch self {
        case .viewed, .toggleViewed, .comment, .note, .explain, .reply: true
        default: false
        }
    }

    // Holding the key down does it again and again. A panel would only flicker, and nobody views a
    // file in the blink of a held key.
    package var repeats: Bool {
        switch self {
        case .previousPullRequest, .nextPullRequest, .previousFile, .nextFile, .previousChange,
            .nextChange:
            true
        default: false
        }
    }

    private static let byKey = Dictionary(
        uniqueKeysWithValues: allCases.compactMap { command in command.key.map { ($0, command) } })

    // The command of a key press, or nil. Caps Lock changes nothing, and a letter with Shift is
    // another key. A sign counts however the keyboard makes it, also with Shift or Option. The
    // chords are the menu bar's.
    package static func of(_ event: KeyEvent) -> ReviewCommand? {
        guard event.isDown, event.modifiers.isDisjoint(with: [.command, .control]) else {
            return nil
        }
        if event.modifiers.contains(.option), !event.modifiers.contains(.shift) {
            if event.key == .named(.arrowUp) { return .previousChange }
            if event.key == .named(.arrowDown) { return .nextChange }
        }
        guard case .text(let text) = event.key, text.count == 1, let typed = text.first
        else { return nil }
        if event.modifiers.contains(.shift), !event.modifiers.contains(.option) {
            if typed.lowercased() == "v" { return .toggleViewed }
            if typed.lowercased() == "m" { return .previousStop }
        }
        if typed.isLetter, !event.modifiers.isDisjoint(with: [.shift, .option]) { return nil }
        return typed.lowercased().first.flatMap { byKey[$0] }
    }
}

// What the menu shows of the review window: what's on, what can't act now, and whether a sheet is
// over it.
public struct ReviewMenuState: Sendable, Equatable {
    package var on: Set<ReviewCommand>
    package var off: Set<ReviewCommand>
    // Why one of them can't act, for the item itself to say.
    package var why: [ReviewCommand: String]
    package var isFullScreen: Bool
    package var hasSheet: Bool
    // In Feedback the keys of the files go through the conversations.
    package var stepsTalks: Bool

    package init(
        on: Set<ReviewCommand> = [], off: Set<ReviewCommand> = [],
        why: [ReviewCommand: String] = [:], isFullScreen: Bool = false, hasSheet: Bool = false,
        stepsTalks: Bool = false
    ) {
        self.on = on
        self.off = off
        self.why = why
        self.isFullScreen = isFullScreen
        self.hasSheet = hasSheet
        self.stepsTalks = stepsTalks
    }

    package func can(_ command: ReviewCommand) -> Bool { !hasSheet && !off.contains(command) }

    // "Update Branch (conflicts with main)" for one that can't act.
    package func title(_ command: ReviewCommand) -> String {
        if stepsTalks, command == .nextFile { return "Next Conversation" }
        if stepsTalks, command == .previousFile { return "Previous Conversation" }
        guard off.contains(command), let why = why[command] else { return command.title }
        return "\(command.title) (\(why))"
    }
}
