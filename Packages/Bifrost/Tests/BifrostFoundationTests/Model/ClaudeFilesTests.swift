import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostFoundation

@Suite("claude files")
struct ClaudeFilesTests {
    private let home = URL(filePath: "/tmp/test-home", directoryHint: .isDirectory)

    @Test func theFilesAreInTheHome() {
        let files = ClaudeFiles(home: home, environment: ["PATH": "/bin"])
        expectEqual(files.projects.path, "/tmp/test-home/.claude/projects")
        expectEqual(files.jsonFolder.path, "/tmp/test-home")
    }

    // Claude Code then has .claude.json in the folder too. It resolves a relative path from the
    // folder of each run, so Bifrost can't follow that one.
    @Test func anotherConfigFolderHoldsThemAll() {
        let files = ClaudeFiles(home: home, environment: [ClaudeFiles.key: "/tmp/other"])
        expectEqual(files.projects.path, "/tmp/other/projects")
        expectEqual(files.jsonFolder.path, "/tmp/other")
        for path in ["", "relative"] {
            expectEqual(
                ClaudeFiles(home: home, environment: [ClaudeFiles.key: path]),
                ClaudeFiles(home: home, environment: [:]))
        }
    }
}
