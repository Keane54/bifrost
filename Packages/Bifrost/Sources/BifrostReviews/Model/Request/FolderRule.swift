// Which folder a round may read on top of its own (docs/behaviour/reviews.md, "What a round can
// read"). One rule covers the folders the user adds in Settings and the ones a variable such as
// NVM_DIR moves, so neither can open the home folder, a folder that holds most of it, or a place
// that holds logins. The rule reads no disk: the round checks the real path with it again, as a
// link can point anywhere.
import Foundation

package enum FolderRule {
    package enum Refusal: Error, Sendable, Equatable {
        case notAPath
        // The home folder, a folder above it, or one that holds the data of most apps.
        case tooWide
        // A place that holds logins (SecretPath), or a folder inside one.
        case secret
        // A character that Claude Code reads as a pattern in a path.
        case pattern
    }

    // Folders of the home that hold too much to open as a whole.
    private static let wide: Set<String> = [
        ".cache", ".claude", ".config", ".local", ".local/share", "library",
        "library/application support", "library/caches", "library/containers",
        "library/group containers", "library/preferences",
    ]

    // Where the other homes and disks are. Claude Code closes them as it closes the home.
    package static let closedRoots = [
        "/Users", "/home", "/root", "/Volumes", "/mnt", "/media", "/run/media", "/srv",
    ]

    // The characters that a path rule of Claude Code reads as a pattern. With one of them in the
    // path a session starts in, Claude Code doesn't close the home folder to commands at all.
    private static let patternCharacters: Set<Character> = ["*", "?", "[", "]", "{", "}"]

    package static func hasPattern(_ path: String) -> Bool {
        path.contains(where: patternCharacters.contains)
    }

    // The absolute path of the text, where "~" is the home, with no "/" at its end. nil for a
    // relative path, a path with a ".." part and a path with a control character.
    package static func path(_ text: String, home: String) -> String? {
        var text = text.trimmingCharacters(in: .whitespaces)
        if text == "~" || text.hasPrefix("~/") { text = home + text.dropFirst() }
        guard text.hasPrefix("/"),
            !text.unicodeScalars.contains(where: {
                CharacterSet.controlCharacters.contains($0)
            })
        else { return nil }
        let parts = text.split(separator: "/").filter { $0 != "." }
        return parts.contains("..") ? nil : "/" + parts.joined(separator: "/")
    }

    // Why the absolute path can't be opened, or nil when it can. The disk of a Mac mostly ignores
    // case, so the rule does too.
    package static func refusal(_ path: String, home: String) -> Refusal? {
        if hasPattern(path) { return .pattern }
        if isInside(home, path) || closedRoots.contains(where: { isInside($0, path) }) {
            return .tooWide
        }
        if isSecret(path, home: home) { return .secret }
        if isInside(path, home), wide.contains(path.dropFirst(home.count + 1).lowercased()) {
            return .tooWide
        }
        return nil
    }

    // True for a place that holds logins, and for a path below one.
    package static func isSecret(_ path: String, home: String) -> Bool {
        SecretPath.allCases.contains { isInside(path, home + "/" + $0.rawValue) }
    }

    // True when the path is the folder or is below it.
    package static func isInside(_ path: String, _ folder: String) -> Bool {
        if folder == "/" { return true }
        let (path, folder) = (path.lowercased(), folder.lowercased())
        return path == folder || path.hasPrefix(folder + "/")
    }

    // The path as the user knows it, with "~" for the home.
    package static func shown(_ path: String, home: String) -> String {
        guard path != home, isInside(path, home) else { return path == home ? "~" : path }
        return "~" + path.dropFirst(home.count)
    }
}
