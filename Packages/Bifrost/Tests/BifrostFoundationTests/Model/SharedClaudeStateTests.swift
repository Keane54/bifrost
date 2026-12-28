import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostFoundation

// The shared paths of a home. Each path is only a value. Only the test of the file paths makes
// folders, in a temporary home.

private let home = URL(fileURLWithPath: "/Users/someone")

// The paths of the value, in the order of its fields. Mirror gives each field, so a new field is
// in the list without a change of the tests.
private func paths(_ state: SharedClaudeState) -> [String] {
    Mirror(reflecting: state).children.compactMap { ($0.value as? URL)?.path }
}

// A path check that reads no file: no path is a link.
private let noLinks = PathCheck(ignoresCase: true, realPath: { _ in nil })

@Suite("shared Claude state", .testTimeLimit)
struct SharedClaudeStateTests {
    // The shared state has only the paths of the user decision of 2026-11-16 and the three
    // folders of phase 5. A new path needs a new review. Each path is under the home that the
    // init gets.
    @Test func theSharedPathsFollowTheHome() {
        for home in [home, URL(fileURLWithPath: "/tmp/x")] {
            let state = SharedClaudeState(home: home)
            let labels = Mirror(reflecting: state).children.map(\.label)
            expectEqual(
                labels,
                [
                    "liveSocket", "modFolder", "skillsFolder", "reviewsFolder",
                    "dailyUpdateFolder", "handoversFolder",
                ])
            let root = home.path
            expectEqual(
                paths(state),
                [
                    "\(root)/.bifrost/live.sock", "\(root)/.bifrost/mod",
                    "\(root)/.bifrost/skills", "\(root)/.bifrost/reviews",
                    "\(root)/.bifrost/daily-update", "\(root)/.bifrost/handovers",
                ])
        }
    }

    // The folders of Reviews, the Daily update and the hand-over notes keep their names in the dot
    // folder (docs/behaviour/stores.md, "The folders in your home").
    @Test func theReviewsDailyUpdateAndHandOverFoldersAreInTheDotFolder() {
        let state = SharedClaudeState(home: home)
        let folders = [
            (state.reviewsFolder, "reviews"), (state.dailyUpdateFolder, "daily-update"),
            (state.handoversFolder, "handovers"),
        ]
        for (folder, name) in folders {
            expectEqual(folder.path, "/Users/someone/.bifrost/\(name)")
            #expect(!folder.path.hasSuffix("/"))
        }
    }

    // A test home from the environment gives each shared path under the test home, and no path
    // under the real home.
    @Test func aTestHomeGivesPathsUnderTheTestHome() {
        let environment = [HomeLocator.testHomeKey: "/tmp/bifrost-test-home/"]
        let choice = HomeLocator.choose(
            variant: .development, environment: environment, realHome: home, check: noLinks)
        guard case .home(let testHome, isTest: true) = choice else {
            Issue.record("The test home was refused: \(choice)")
            return
        }
        let state = SharedClaudeState(home: testHome)
        expectEqual(paths(state).count, 6)
        for path in paths(state) {
            #expect(path.hasPrefix("/tmp/bifrost-test-home/"), "\(path)")
            #expect(!path.hasPrefix(home.path), "\(path)")
        }
    }

    // A file path gets no "/" at its end, also when a folder is at the path, so a text that names
    // the path shows it as it is.
    @Test func aFolderAtAFilePathAddsNoSlash() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let file = ".bifrost/live.sock"
        try FileManager.default.createDirectory(
            atPath: folder.appending(file), withIntermediateDirectories: true)
        let state = SharedClaudeState(home: folder.url)
        expectEqual(state.liveSocket.path(percentEncoded: false), folder.appending(file))
    }

    // The shared state never gives a folder of the stores.
    @Test func noSharedPathIsInApplicationSupport() {
        let state = SharedClaudeState(home: home)
        expectEqual(paths(state).count, 6)
        for path in paths(state) {
            #expect(!path.contains("Library/Application Support"))
            #expect(path.hasPrefix("/Users/someone/"))
        }
    }
}
