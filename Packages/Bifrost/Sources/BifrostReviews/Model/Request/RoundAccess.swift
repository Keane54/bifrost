// What one round may read next to its own folders. Bifrost makes it from the disk and the
// environment of the sessions right before the turn (RoundAccessFinder), and never from anything
// in the repository, a comment or a result.
import BifrostFoundation
import Foundation

// A tool that the user's own shell would start from a folder that's closed to rounds. Bifrost then
// refuses its name as a command and closes every other copy of it as well, so a check stops with
// an error rather than running with another version that nobody asked for.
package struct ClosedTool: Sendable, Equatable {
    package var name: String
    // The absolute path of the folder to open for it.
    package var folder: String
    // True when another copy can still start. Closing a link or a script stops it, but macOS starts
    // a program file that can't be read, so a check that reaches it is only noticed afterwards
    // (RoundRecord.others).
    package var hasOtherCopy: Bool

    package init(name: String, folder: String, hasOtherCopy: Bool = false) {
        self.name = name
        self.folder = folder
        self.hasOtherCopy = hasOtherCopy
    }
}

package struct RoundAccess: Sendable, Equatable {
    // The paths that the round's commands can read, sorted: the folders of the build tools that
    // exist and the ones the user added in Settings, each with its real path when it's reached
    // through a link.
    package var folders: [String]

    // The names of the variables that the round's commands don't get, sorted (SecretVariables).
    package var secretVariables: [String]

    package var closedTools: [ClosedTool]
    // The other copies of the closed tools, for the sandbox to close.
    package var closedCopies: [String]
    // Files with logins inside the opened folders, for the sandbox to close: npm's settings that go
    // with one version of Node.
    package var closedFiles: [String]

    package init(
        folders: [String] = [], secretVariables: [String] = [], closedTools: [ClosedTool] = [],
        closedCopies: [String] = [], closedFiles: [String] = []
    ) {
        self.folders = folders
        self.secretVariables = secretVariables
        self.closedTools = closedTools
        self.closedCopies = closedCopies
        self.closedFiles = closedFiles
    }

    // The file that tells the session what it can't use, so it doesn't try (docs/behaviour/
    // reviews.md, "Checks that couldn't run"). refusedBefore: the places that earlier rounds of the
    // PR were refused.
    package func file(refusedBefore: [RefusedPlace], home: String) -> Data? {
        let value: JSONValue = [
            "network": "none",
            "closedTools": .array(
                closedTools.map {
                    [
                        "name": .string($0.name),
                        "folder": .string(FolderRule.shown($0.folder, home: home)),
                    ]
                }),
            "refusedBefore": .array(
                refusedBefore.filter { $0.isStillClosed(self) }
                    .map { .string(FolderRule.shown($0.path, home: home)) }),
        ]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try? encoder.encode(value)
    }
}
