import BifrostTestSupport
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

// The rows of the file list (docs/behaviour/review-window.md, "Files").
@Suite("the file list", .testTimeLimit)
@MainActor
struct FileRowsTests {
    private let workspace: Workspace
    private var files: FilesPage { workspace.page.files }

    init() throws { workspace = try Workspace() }

    private func load(_ paths: [String], generated: Set<String> = []) async throws {
        workspace.links.compare = { now, scope in
            var made = Workspace.comparison(now, scope, files: 0)
            made.files = paths.map {
                ChangedFile(
                    path: $0, old: nil, new: now.head.hex,
                    hunks: [Hunk(left: nil, right: 1...100)],
                    generated: generated.contains($0) ? "Lockfile" : nil)
            }
            return made
        }
        workspace.page.open(try Workspace.key(1))
        workspace.page.section = .files
        await files.loading?.value
    }

    private var ids: [String] { FileListController.rows(workspace.page).map(\.id) }

    @Test func eachFolderHasAHeadingThatFoldsIt() async throws {
        try await load(
            ["src/a.ts", "src/b.ts", "src/deep/c.ts", "src/a.test.ts", "x.lock"],
            generated: ["x.lock"])
        expectEqual(
            ids,
            [
                "folder:src", "src/a.ts", "src/b.ts", "folder:src/deep", "src/deep/c.ts",
                // The tests come after the source, so their folder is there again.
                "folder:src'", "src/a.test.ts", "folder:Generated", "x.lock",
            ])
        files.folders["folder:src"] = false
        #expect(!ids.contains("src/a.ts") && ids.contains("src/a.test.ts"))
        // A filter finds what's folded too.
        files.filter = "a.ts"
        #expect(ids.contains("src/a.ts"))
        // Another pull request starts with everything there.
        workspace.page.open(try Workspace.key(2))
        workspace.page.section = .files
        await files.loading?.value
        #expect(ids.contains("src/a.ts"))
    }

    // With many files only the folder you're in is open, and the others say what's left in them.
    @Test func aLongListStartsFolded() async throws {
        let paths = (0..<3).flatMap { folder in
            (0..<20).map { "src/part\(folder)/file\($0).ts" }
        }
        try await load(paths)
        files.go(to: "src/part1/file3.ts")
        #expect(ids.count == 23 && ids.contains("src/part1/file3.ts"))
        files.folders["folder:src/part0"] = true
        expectEqual(ids.count, 43)
    }

    @Test func theMarksSayWhatIsInAFile() async throws {
        try await load(["src/a.ts", "src/b.ts"])
        files.heard(.needs(path: "src/b.ts"))
        await files.diffs["src/b.ts"]?.value
        #expect(FileMarks.all(workspace.page).isEmpty)
        workspace.page.writing.comment(on: FindingPlace(path: "src/b.ts", line: 1, side: .right))
        expectEqual(FileMarks.all(workspace.page), ["src/b.ts": .draft])
    }
}
