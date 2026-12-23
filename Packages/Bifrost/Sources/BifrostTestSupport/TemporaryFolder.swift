import Dispatch
import Foundation
import Testing

// A new empty folder for one test, with mode 0700. The test removes it with remove(), for
// example in a defer: the path is free at once, and the content goes in the background. Outside
// the test sandbox, the init records an issue and throws (TestSandbox), so no test writes a
// real file outside the sandbox.
//
// The default folder goes in TMPDIR whenever that's an absolute path to a folder, so a run can be
// given a temp folder of its own, wherever it is, and in the user's temp folder otherwise, as
// Foundation's temporaryDirectory always gives that one whatever TMPDIR says. A short folder is
// /tmp/bk-<8 hex characters>: a socket path in it stays below the limit of 103 bytes.
package struct TemporaryFolder: Sendable {
    package struct Failure: Error {
        package var code: Int32
    }

    package let path: String

    package init(short: Bool = false) throws {
        try self.init(in: short ? "/tmp" : Self.parent, short: short)
    }

    // A new folder in parent, which the tests of where a folder goes give themselves.
    package init(in parent: String, short: Bool = false) throws {
        try TestSandbox.require()
        let base = parent.hasSuffix("/") ? String(parent.dropLast()) : parent
        while true {
            let name =
                short
                ? String(format: "%@/bk-%08x", base, UInt32.random(in: .min ... .max))
                : "\(base)/bifrost-test-\(UUID().uuidString)"
            if mkdir(name, 0o700) == 0 {
                path = name
                return
            }
            let code = errno
            if code != EEXIST { throw Failure(code: code) }
        }
    }

    // Where a folder that isn't short goes: TMPDIR, and the user's temp folder otherwise.
    // SharedScript puts its one copy here too, as a hard link to it has to be on the same disk as
    // the test's folder.
    package static var parent: String {
        parent(for: ProcessInfo.processInfo.environment["TMPDIR"])
    }

    // Where a folder that isn't short goes for a TMPDIR of given, nil for none: given itself when
    // it's an absolute path to a folder, and the user's temp folder otherwise. It's spelt as
    // Bifrost standardises a path, /tmp/... for /private/tmp/..., which is the same folder, as
    // tests compare a path Bifrost has standardised with the folder's own. TMPDIR can have no
    // link in it at all, so a test that needs its folder reached through a link, as the user's
    // temp folder is (/var/folders/... behind /private/var), makes the link itself.
    package static func parent(for given: String?) -> String {
        if let given, given.hasPrefix("/") {
            let standard = (given as NSString).standardizingPath
            var isFolder: ObjCBool = false
            if FileManager.default.fileExists(atPath: standard, isDirectory: &isFolder),
                isFolder.boolValue
            {
                return standard
            }
        }
        return FileManager.default.temporaryDirectory.path(percentEncoded: false)
    }

    // The file URL of the folder.
    package var url: URL { URL(filePath: path, directoryHint: .isDirectory) }

    // The path with no link in it. The temp folders of macOS are behind links (/tmp and /var).
    package var realPath: String {
        guard let resolved = Darwin.realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    // The path of a file or folder in the folder.
    package func appending(_ name: String) -> String { "\(path)/\(name)" }

    // The mark in the name of a folder that remove() renamed: <path>.gone-<UUID>. After the
    // tests, scripts/run-sandboxed.sh removes each such folder that is left.
    package static let goneMark = ".gone-"

    // Remove the folder and its content. One rename takes the folder off its path at once, on
    // the thread of the caller, so the path is free and no later write can make a file in it.
    // The removal of the content runs on a queue of its own, so it never holds the thread of
    // the caller (often the main actor). A folder that the rename cannot move is removed in
    // place, at once.
    package func remove() {
        let gone = "\(path)\(Self.goneMark)\(UUID().uuidString)"
        guard Darwin.rename(path, gone) == 0 else {
            if errno != ENOENT { Self.removeContent(path) }
            return
        }
        Self.removals.async { Self.removeContent(gone) }
    }

    // Removes the folder as remove() does, but only once the test's body has ended and wait has
    // too, for a folder whose stores may still be saving into it, such as a rig's. A save that
    // lands after the rename makes the folder's whole path again, which nothing would remove, so
    // the rig waits for its stores' last saves as a quit does. It needs the waitsForCleanup trait
    // on the test's suite (TestCleanup).
    package func remove(
        sourceLocation: SourceLocation = #_sourceLocation,
        after wait: @escaping @Sendable () async -> Void
    ) {
        TestCleanup.afterTest(sourceLocation: sourceLocation) {
            await wait()
            remove()
        }
    }

    // The queue of the removals of the renamed folders.
    private static let removals = DispatchQueue(label: "bifrost.test.removals", qos: .utility)

    // Remove the folder and its content. A write through a descriptor that was open before the
    // rename can end during the removal and leave a file, and then the removal fails because
    // the folder is not empty. Thus the removal tries again, at most 50 times, 20 ms apart.
    private static func removeContent(_ path: String) {
        for _ in 0..<50 {
            do {
                try FileManager.default.removeItem(atPath: path)
                return
            } catch {
                if !FileManager.default.fileExists(atPath: path) { return }
                usleep(20_000)
            }
        }
    }
}
