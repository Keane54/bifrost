import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostFoundation

// The lock of a store folder. A second take of the lock file in this process is a second open
// file description, as a second copy of the app has, so flock refuses it too.

private func mode(_ path: String) -> mode_t {
    var info = stat()
    guard lstat(path, &info) == 0 else { return 0 }
    return info.st_mode & 0o777
}

@Suite("the lock of a store folder", .testTimeLimit)
struct FileLockTests {
    // The take makes the folder and the lock file with private modes. A second take is held,
    // and after the release a new take works. A second release does nothing.
    @Test func aSecondTakeIsHeldUntilTheRelease() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let lockFile = folder.url.appending(path: "store/.lock")
        let lock = try FileLock.take(lockFile)
        #expect(throws: FileLock.Failure.held) { try FileLock.take(lockFile) }
        expectEqual(mode(folder.path + "/store/.lock"), 0o600)
        expectEqual(mode(folder.path + "/store"), 0o700)
        lock.release()
        lock.release()
        try FileLock.take(lockFile).release()
    }

    // A child that forkpty starts shares the lock's open file description until its exec, so the
    // release has to free the lock while that copy is still open, or a new take in that window is
    // held. A duplicate of the descriptor stands in for the child's copy.
    @Test func theReleaseFreesTheLockWhileAForkedCopyIsOpen() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let lockFile = folder.url.appending(path: "store/.lock")
        let lock = try FileLock.take(lockFile)
        let copy = fcntl(lock.descriptor, F_DUPFD_CLOEXEC, 0)
        try #require(copy >= 0)
        defer { close(copy) }
        lock.release()
        expectEqual(lock.descriptor, -1)
        try FileLock.take(lockFile).release()
    }

    // A folder and a lock file that are there get the private modes.
    @Test func theTakeSetsThePrivateModes() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let store = folder.path + "/store"
        try FileManager.default.createDirectory(
            atPath: store, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o755])
        #expect(FileManager.default.createFile(atPath: store + "/.lock", contents: nil))
        expectEqual(chmod(store + "/.lock", 0o644), 0)
        try FileLock.take(URL(filePath: store + "/.lock")).release()
        expectEqual(mode(store), 0o700)
        expectEqual(mode(store + "/.lock"), 0o600)
    }

    // A link at the folder or at the lock file, and a lock file that is not a regular file, are
    // refused: the lock is never the lock of another item.
    @Test func aLinkOrAFolderIsRefused() throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let real = folder.path + "/real"
        try FileManager.default.createDirectory(atPath: real, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(
            atPath: folder.path + "/linked", withDestinationPath: real)
        #expect(throws: FileLock.Failure.self) {
            try FileLock.take(URL(filePath: folder.path + "/linked/.lock"))
        }
        let store = folder.path + "/store"
        try FileManager.default.createDirectory(atPath: store, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(
            atPath: store + "/.lock", withDestinationPath: real + "/other")
        #expect(throws: FileLock.Failure.self) {
            try FileLock.take(URL(filePath: store + "/.lock"))
        }
        #expect(!FileManager.default.fileExists(atPath: real + "/other"))
        let other = folder.path + "/other"
        try FileManager.default.createDirectory(
            atPath: other + "/.lock", withIntermediateDirectories: true)
        #expect(throws: FileLock.Failure.self) {
            try FileLock.take(URL(filePath: other + "/.lock"))
        }
    }
}
