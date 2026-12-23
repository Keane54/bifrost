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

// The user's temp folder as macOS gives it, the one a folder goes in without a usable TMPDIR.
private func userTempFolder() -> String {
    var buffer = [UInt8](repeating: 0, count: Int(PATH_MAX))
    let length = buffer.withUnsafeMutableBufferPointer { bytes in
        bytes.withMemoryRebound(to: CChar.self) {
            confstr(_CS_DARWIN_USER_TEMP_DIR, $0.baseAddress, $0.count)
        }
    }
    guard length > 0 else { return "" }
    return String(decoding: buffer.prefix(length - 1), as: UTF8.self)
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

    // A run can give its tests a folder of its own with TMPDIR, and each folder goes in it, however
    // it's written and whether or not a link leads to it. With no TMPDIR, or one that isn't a
    // folder, it's the user's temp folder. The real paths are compared, as finding nothing left in
    // TMPDIR after a run can't tell a run that cleaned up there from one that wrote somewhere else.
    @Test func aFolderGoesInTheRunsTMPDIR() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        var isFolder: ObjCBool = false
        let expected =
            if let given = ProcessInfo.processInfo.environment["TMPDIR"], given.hasPrefix("/"),
                FileManager.default.fileExists(atPath: given, isDirectory: &isFolder),
                isFolder.boolValue
            {
                given
            } else {
                userTempFolder()
            }
        #expect(realPath(of: parentPath(of: folder.path)) == realPath(of: expected))
    }

    // Whatever the run's own TMPDIR, a TMPDIR of a folder in /tmp spelt either way gets the
    // folder it names, spelt /tmp/..., the way Bifrost standardises a path.
    @Test(arguments: ["/tmp", "/private/tmp"])
    func eachSpellingOfTmpGetsTheFolderItNames(_ spelling: String) throws {
        let base = try TemporaryFolder(short: true)
        defer { base.remove() }
        let name = (base.path as NSString).lastPathComponent
        let folder = try TemporaryFolder(in: TemporaryFolder.parent(for: "\(spelling)/\(name)"))
        #expect(realPath(of: parentPath(of: folder.path)) == base.realPath)
        #expect(parentPath(of: folder.path) == "/tmp/\(name)")
    }

    // A TMPDIR with no link anywhere in its path, outside /private, so no other spelling stands in
    // for it, is taken as it is: /usr, which needs no write, and a folder made in the package's
    // own .build. TMPDIR was once only taken when it sat behind a link, and these got the user's
    // temp folder instead, while a folder in the run's own TMPDIR can't show it, as its real path
    // is under /private and standardises back to /tmp/... or /var/....
    @Test func aTMPDIRWithNoLinkInItIsTakenAsItIs() throws {
        #expect(TemporaryFolder.parent(for: "/usr") == "/usr")
        let package = URL(filePath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let builds = package.appending(path: ".build/temporary-folder-tests").path(
            percentEncoded: false)
        try FileManager.default.createDirectory(atPath: builds, withIntermediateDirectories: true)
        let base = try TemporaryFolder(in: realPath(of: builds))
        defer { base.remove() }
        let given = base.path
        #expect(realPath(of: given) == given)
        let folder = try TemporaryFolder(in: TemporaryFolder.parent(for: given))
        #expect(realPath(of: parentPath(of: folder.path)) == given)
        #expect(parentPath(of: folder.path) == (given as NSString).standardizingPath)
    }

    // A second remove, or a remove of a folder that is gone, does nothing.
    @Test func aRemoveOfAFolderThatIsGoneDoesNothing() throws {
        let folder = try TemporaryFolder(short: true)
        folder.remove()
        folder.remove()
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }
}
