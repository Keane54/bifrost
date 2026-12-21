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

    // Whatever the run's own TMPDIR, a TMPDIR of a folder by its real path, with no link anywhere
    // in it, and of a folder in /tmp spelt either way, each gets the folder it names, the /tmp
    // ones spelt /tmp/..., the way Bifrost standardises a path.
    @Test(arguments: ["no link", "/tmp", "/private/tmp"])
    func eachTMPDIRGetsTheFolderItNames(_ spelling: String) throws {
        let base = try spelling == "no link" ? TemporaryFolder() : TemporaryFolder(short: true)
        defer { base.remove() }
        let name = (base.path as NSString).lastPathComponent
        let given = spelling == "no link" ? base.realPath : "\(spelling)/\(name)"
        let folder = try TemporaryFolder(in: TemporaryFolder.parent(for: given))
        #expect(realPath(of: parentPath(of: folder.path)) == base.realPath, "\(given)")
        if spelling != "no link" { #expect(parentPath(of: folder.path) == "/tmp/\(name)") }
    }

    // A second remove, or a remove of a folder that is gone, does nothing.
    @Test func aRemoveOfAFolderThatIsGoneDoesNothing() throws {
        let folder = try TemporaryFolder(short: true)
        folder.remove()
        folder.remove()
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }
}
