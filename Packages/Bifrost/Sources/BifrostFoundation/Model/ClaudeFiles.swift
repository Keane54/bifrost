import Foundation

// Where Claude Code keeps its own files, which Bifrost only reads: the transcripts, its settings
// and the folders it trusts. That's ~/.claude, with .claude.json beside it in the home, unless
// CLAUDE_CONFIG_DIR names another folder, which then has .claude.json in it. The environment is
// the one the claude runs get, as they decide which files Claude Code writes.
package struct ClaudeFiles: Sendable, Equatable {
    package static let key = "CLAUDE_CONFIG_DIR"

    // The folder with settings.json and the projects folder.
    package let folder: URL
    // The folder that .claude.json is in.
    package let jsonFolder: URL

    package init(home: URL, environment: [String: String]) {
        // A relative path would start at the folder of each run, so nobody can say where it is.
        if let named = environment[Self.key], named.hasPrefix("/") {
            folder = URL(filePath: named, directoryHint: .isDirectory)
            jsonFolder = folder
        } else {
            folder = home.appending(path: ".claude", directoryHint: .isDirectory)
            jsonFolder = home
        }
    }

    // The transcripts, in a folder for each project.
    package var projects: URL {
        folder.appending(path: "projects", directoryHint: .isDirectory)
    }
}
