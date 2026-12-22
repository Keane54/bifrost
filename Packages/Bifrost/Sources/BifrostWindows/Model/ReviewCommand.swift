// What the review window does at a key or from its menu (docs/behaviour/review-window.md, "Keys"),
// as plain data. No command here approves, requests changes, resolves or merges: those are buttons.
import BifrostKeyboard

public enum ReviewCommand: Sendable, Hashable, CaseIterable {
    case overview, files, checks
    case pullRequests, fileList, notes, codeOnly
    case previousPullRequest, nextPullRequest, search, refresh
    case openOnGitHub, shortcuts

    package var title: String {
        switch self {
        case .overview: "Overview"
        case .files: "Files"
        case .checks: "Checks"
        case .pullRequests: "Pull Requests List"
        case .fileList: "Files List"
        case .notes: "Notes"
        case .codeOnly: "Code Only"
        case .previousPullRequest: "Previous Pull Request"
        case .nextPullRequest: "Next Pull Request"
        case .search: "Search Pull Requests"
        case .refresh: "Refresh"
        case .openOnGitHub: "Open on GitHub"
        case .shortcuts: "Keyboard Shortcuts"
        }
    }

    // The key, as it's typed. Refresh has none, as Bifrost looks by itself.
    package var key: Character? {
        switch self {
        case .overview: "1"
        case .files: "2"
        case .checks: "3"
        case .pullRequests: "q"
        case .fileList: "f"
        case .notes: "p"
        case .codeOnly: "."
        case .previousPullRequest: "["
        case .nextPullRequest: "]"
        case .search: "/"
        case .refresh: nil
        case .openOnGitHub: "o"
        case .shortcuts: "?"
        }
    }

    // Holding the key down does it again and again. A panel would only flicker.
    package var repeats: Bool { self == .previousPullRequest || self == .nextPullRequest }

    private static let byKey = Dictionary(
        uniqueKeysWithValues: allCases.compactMap { command in command.key.map { ($0, command) } })

    // The command of a key press, or nil. Caps Lock changes nothing, and a letter with Shift is
    // another key. A sign counts however the keyboard makes it, also with Shift or Option.
    package static func of(_ event: KeyEvent) -> ReviewCommand? {
        guard event.isDown, event.modifiers.isDisjoint(with: [.command, .control]),
            case .text(let text) = event.key, text.count == 1, let typed = text.first
        else { return nil }
        if typed.isLetter, !event.modifiers.isDisjoint(with: [.shift, .option]) { return nil }
        return typed.lowercased().first.flatMap { byKey[$0] }
    }
}

// What the menu shows of the review window: what's on, what can't act now, and whether a sheet is
// over it.
public struct ReviewMenuState: Sendable, Equatable {
    package var on: Set<ReviewCommand>
    package var off: Set<ReviewCommand>
    package var isFullScreen: Bool
    package var hasSheet: Bool

    package init(
        on: Set<ReviewCommand> = [], off: Set<ReviewCommand> = [], isFullScreen: Bool = false,
        hasSheet: Bool = false
    ) {
        self.on = on
        self.off = off
        self.isFullScreen = isFullScreen
        self.hasSheet = hasSheet
    }

    package func can(_ command: ReviewCommand) -> Bool { !hasSheet && !off.contains(command) }
}
