// The list of "Folders that rounds may read" in Settings > Pull requests
// (docs/behaviour/reviews.md, "What a round can read"). Only the user adds to it, there. An entry
// in the home is kept with "~", so the list means the same on another Mac.
import BifrostFoundation

package enum AddedFolder {
    // The most entries of the list.
    package static let maxEntries = 20

    package static let notAPath = "Type a full path, such as ~/.foo."
    package static let missing = "There's no folder at that path."
    package static let tooWide = "That's too much to open. Pick a folder inside it."
    package static let secret = "That folder holds logins, so it stays closed."
    package static let pattern = "A path with * ? [ ] { or } can't be opened."
    package static let copy = "That folder is already in the list."
    package static let notNow = "Bifrost can't check a folder right now. Restart it and try again."
    package static let full = "You can keep up to \(maxEntries) folders."

    // Stands for the home of any Mac, so the settings file can be checked without knowing it. The
    // round checks each entry again with the real home and the real path (RoundAccessFinder).
    private static let anyHome = "/~"

    // The clean form of an entry, or nil for one that the rule refuses.
    package static func clean(_ text: String) -> String? {
        guard let path = FolderRule.path(text, home: anyHome),
            FolderRule.refusal(path, home: anyHome) == nil
        else { return nil }
        return FolderRule.shown(path, home: anyHome)
    }

    // The typed text as an entry of the list, or why the list doesn't take it. realPath gives
    // where the path leads, and nil when nothing is there.
    package static func entry(
        _ text: String, list: [String], home: String, realPath: (String) -> String?
    ) -> Result<String, Refusal> {
        guard let path = FolderRule.path(text, home: home) else {
            return .failure(Refusal(notAPath))
        }
        if let refusal = FolderRule.refusal(path, home: home) { return .failure(words(refusal)) }
        guard let real = realPath(path) else { return .failure(Refusal(missing)) }
        if let refusal = FolderRule.refusal(real, home: realPath(home) ?? home) {
            return .failure(words(refusal))
        }
        let entry = FolderRule.shown(path, home: home)
        if list.contains(where: { $0.lowercased() == entry.lowercased() }) {
            return .failure(Refusal(copy))
        }
        return list.count >= maxEntries ? .failure(Refusal(full)) : .success(entry)
    }

    package struct Refusal: Error, Sendable, Equatable {
        package let message: String

        init(_ message: String) { self.message = message }
    }

    private static func words(_ refusal: FolderRule.Refusal) -> Refusal {
        switch refusal {
        case .notAPath: Refusal(notAPath)
        case .tooWide: Refusal(tooWide)
        case .secret: Refusal(secret)
        case .pattern: Refusal(pattern)
        }
    }
}
