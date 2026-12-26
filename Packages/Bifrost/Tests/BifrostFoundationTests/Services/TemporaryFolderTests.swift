import BifrostTestSupport
import Foundation
import Testing

// The temporary folder of a test (TemporaryFolder in BifrostTestSupport). remove() frees the path
// at once with a rename, and removes the content in the background.

// The path with every link in it resolved, or the path itself when it can't be.
private func realPath(of path: String) -> String {
    guard let resolved = realpath(path, nil) else { return path }
    defer { free(resolved) }
    return String(cString: resolved)
}

private func parentPath(of path: String) -> String {
    (path as NSString).deletingLastPathComponent
}

@Suite("the temporary folder of a test", .testTimeLimit)
struct TemporaryFolderTests {
    @Test func removeFreesThePathAtOnceAndThenRemovesTheContent() async throws {
        let folder = try TemporaryFolder()
        let manager = FileManager.default
        try manager.createDirectory(
            atPath: folder.appending("sub"), withIntermediateDirectories: false)
        try Data("x".utf8).write(to: URL(fileURLWithPath: folder.appending("sub/file")))
        let parent = (folder.path as NSString).deletingLastPathComponent
        let name = (folder.path as NSString).lastPathComponent
        folder.remove()
        #expect(!manager.fileExists(atPath: folder.path))
        // The renamed folder goes too.
        #expect(
            await waitUntil {
                let names = (try? manager.contentsOfDirectory(atPath: parent)) ?? []
                return !names.contains { $0.hasPrefix(name + TemporaryFolder.goneMark) }
            })
    }

    // Each folder goes in the run's own, which scripts/run-sandboxed.sh removes when the run ends,
    // so another run's end can't take it away. The real paths are compared, as finding nothing
    // left in there after a run can't tell a run that cleaned up from one that wrote somewhere
    // else.
    @Test func aFolderGoesInTheRunsFolder() throws {
        let run = try #require(
            ProcessInfo.processInfo.environment[TemporaryFolder.runVariable])
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        expectEqual(realPath(of: parentPath(of: folder.path)), realPath(of: run))
    }

    // The one copy of a fake program's script is in the run's folder too, and not under a name that
    // anything sweeps while tests still link to it.
    @Test func aSharedScriptGoesInTheRunsFolder() throws {
        let run = try #require(
            ProcessInfo.processInfo.environment[TemporaryFolder.runVariable])
        let script = try SharedScript("script", text: "#!/bin/sh\nexit 0\n", warm: [])
        let folder = parentPath(of: script.path)
        expectEqual(realPath(of: parentPath(of: folder)), realPath(of: run))
        #expect(!folder.contains(TemporaryFolder.goneMark))
    }

    // A short folder is in /tmp, which no run sweeps, so it's moved into the run's folder. Renamed
    // beside itself, it would stay for good when the process ends early.
    @Test func aShortFolderLeavesTmpWhenItIsRemoved() throws {
        let folder = try TemporaryFolder(short: true)
        let name = (folder.path as NSString).lastPathComponent
        // Enough content that a folder renamed in /tmp would still be there to see.
        for index in 0..<500 {
            try Data().write(to: URL(fileURLWithPath: folder.appending("\(index)")))
        }
        folder.remove()
        let left = try FileManager.default.contentsOfDirectory(atPath: "/tmp")
        #expect(!left.contains { $0.hasPrefix(name) })
    }

    // Whatever the run's own folder, one in /tmp spelt either way gets the folder it names,
    // spelt /tmp/..., the way Bifrost standardises a path.
    @Test(arguments: ["/tmp", "/private/tmp"])
    func eachSpellingOfTmpGetsTheFolderItNames(_ spelling: String) throws {
        let base = try TemporaryFolder(short: true)
        defer { base.remove() }
        let name = (base.path as NSString).lastPathComponent
        let folder = try TemporaryFolder(in: TemporaryFolder.parent(for: "\(spelling)/\(name)"))
        expectEqual(realPath(of: parentPath(of: folder.path)), base.realPath)
        expectEqual(parentPath(of: folder.path), "/tmp/\(name)")
    }

    // A folder with no link anywhere in its path, outside /private, so no other spelling stands in
    // for it, is taken as it is: /usr, which needs no write, and a folder made in the package's
    // own .build. One was once only taken when it sat behind a link, and these got the user's
    // temp folder instead, while a folder in the run's own can't show it, as its real path
    // is under /private and standardises back to /tmp/... or /var/....
    @Test func aFolderWithNoLinkInItsPathIsTakenAsItIs() throws {
        expectEqual(TemporaryFolder.parent(for: "/usr"), "/usr")
        let package = URL(filePath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let builds = package.appending(path: ".build/temporary-folder-tests").path(
            percentEncoded: false)
        try FileManager.default.createDirectory(atPath: builds, withIntermediateDirectories: true)
        let base = try TemporaryFolder(in: realPath(of: builds))
        defer { base.remove() }
        let given = base.path
        expectEqual(realPath(of: given), given)
        let folder = try TemporaryFolder(in: TemporaryFolder.parent(for: given))
        expectEqual(realPath(of: parentPath(of: folder.path)), given)
        expectEqual(parentPath(of: folder.path), (given as NSString).standardizingPath)
    }

    // A second remove, or a remove of a folder that is gone, does nothing.
    @Test func aRemoveOfAFolderThatIsGoneDoesNothing() throws {
        let folder = try TemporaryFolder(short: true)
        folder.remove()
        folder.remove()
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }
}
