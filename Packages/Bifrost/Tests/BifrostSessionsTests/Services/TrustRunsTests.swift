// The check of a trust run (docs/behaviour/pty.md, "The trust run"): only a real folder strictly
// below the real path of the root gives a run. The tests make the folders, the files and the
// links in a temporary folder.
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostSessions

@Suite("trust runs", .testTimeLimit)
struct TrustRunsTests {
    @Test func onlyAFolderBelowTheRootGivesARun() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let fm = FileManager.default
        let real = folder.realPath
        let root = real + "/repos"
        try fm.createDirectory(atPath: root + "/owner/repo", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: real + "/repos-sibling", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: real + "/outside", withIntermediateDirectories: true)
        try "x".write(toFile: root + "/owner/file", atomically: false, encoding: .utf8)
        try fm.createSymbolicLink(
            atPath: root + "/owner/out", withDestinationPath: real + "/outside")
        try fm.createSymbolicLink(
            atPath: root + "/owner/in", withDestinationPath: root + "/owner/repo")
        let rootURL = URL(filePath: root, directoryHint: .isDirectory)

        func check(_ path: String) async -> CheckedTrustRun? {
            await TrustRuns.check(folder: URL(filePath: path), root: rootURL)
        }

        await expectEqual(check(root + "/owner/repo")?.folder, root + "/owner/repo")
        // The root of the temporary folder is behind a link (/var): the root may be given in
        // either form, and the run gets the real path.
        let linked = await TrustRuns.check(
            folder: URL(filePath: folder.path + "/repos/owner/repo"),
            root: URL(filePath: folder.path + "/repos", directoryHint: .isDirectory))
        expectEqual(linked?.folder, root + "/owner/repo")
        // A link that stays below the root gives the real folder.
        await expectEqual(check(root + "/owner/in")?.folder, root + "/owner/repo")
        #expect(await check(root) == nil)
        #expect(await check(root + "/") == nil)
        #expect(await check(real + "/repos-sibling") == nil)
        #expect(await check(root + "/owner/repo/../..") == nil)
        #expect(await check(root + "/owner/out") == nil)
        #expect(await check(root + "/owner/file") == nil)
        #expect(await check(root + "/owner/missing") == nil)
    }

    // The folder that claude refused gives a run for its real path, and nothing else does.
    @Test func aRefusedFolderGivesARunForItsRealPath() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let real = folder.realPath
        try FileManager.default.createDirectory(
            atPath: real + "/project", withIntermediateDirectories: true)
        try "x".write(toFile: real + "/file", atomically: false, encoding: .utf8)
        try FileManager.default.createSymbolicLink(
            atPath: real + "/link", withDestinationPath: real + "/project")
        func check(_ name: String) async -> String? {
            await TrustRuns.check(refused: RefusedFolder(path: real + name))?.folder
        }
        await expectEqual(check("/project"), real + "/project")
        await expectEqual(check("/link"), real + "/project")
        #expect(await check("/file") == nil)
        #expect(await check("/gone") == nil)
    }
}
