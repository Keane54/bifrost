import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

// What the git that remembers says about files that somebody else changed.
@Suite(.testTimeLimit)
struct KnownGitTests {
    private let folder: TemporaryFolder
    private let known: KnownGit
    private var root: String { folder.realPath }

    init() throws {
        folder = try TemporaryFolder()
        known = KnownGit(root: folder.realPath, skipping: [], apart: folder.realPath + "/apart")
        for name in ["index", "gitdir"] { try write(name) }
        _ = known.check()
    }
    private func write(_ name: String) throws {
        try name.write(toFile: root + "/" + name, atomically: false, encoding: .utf8)
    }

    // A folder goes file by file, and a look can come after any of them.
    @Test func aLookHalfwayThroughAChangeOfBifrostsIsNoSurprise() throws {
        known.changing(true)
        for name in ["index", "gitdir"] {
            try FileManager.default.removeItem(atPath: root + "/" + name)
            _ = known.check()
        }
        known.changing(false)
        _ = known.check()
        expectEqual(known.surprises, [])
    }

    @Test func aFileThatNobodySaidAnythingAboutIsASurprise() throws {
        known.changing(true)
        known.changing(false)
        _ = known.check()
        try FileManager.default.removeItem(atPath: root + "/index")
        try write("new")
        _ = known.check()
        expectEqual(known.surprises, ["index is gone", "new"])
    }

    // Also when it fails, as half of it may have happened by then.
    @Test func bifrostSaysWhenAChangeBeginsAndEnds() throws {
        let said = Recorder<Bool>()
        let folders = RepoFolders(
            root: root, saved: root + "/apart", changing: { said.record($0) })
        try folders.remove(root + "/index")
        expectEqual(said.values, [true, false])
        #expect(throws: FileError.self) { try folders.writeNew(root + "/gitdir", Data()) }
        expectEqual(said.values, [true, false, true, false])
    }
}
