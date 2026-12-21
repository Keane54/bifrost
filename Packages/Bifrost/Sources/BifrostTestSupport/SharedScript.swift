import BifrostFoundation
import Darwin
import Foundation

// One copy of a fake program's script for the whole test run, which each test links into its own
// folder rather than writing its own.
//
// The Mac's endpoint scanner checks a script the first time it starts, one at a time, and the
// script can't run until it has. With a new fake host and fake CLI written for every rig, the 250
// or so a full run starts in its first ten seconds queued for up to 45 s. A shared script is
// checked once, at its warm start here, and a hard link to it is the same file to the scanner, so
// the links start at once. A link's own path is the script's $0, which is how it finds the test's
// folder.
//
// Its folder is named like one TemporaryFolder.remove() has renamed, so scripts/run-sandboxed.sh
// removes it once the run ends.
package final class SharedScript: Sendable {
    package struct Failure: Error {
        package var step: String
        package var code: Int32
    }

    // The one copy.
    package let path: String

    // Writes the script under the name and starts it once with warm, which it must take as "do
    // nothing and exit 0", and waits for it, so this blocks for as long as the scanner takes.
    package init(_ name: String, text: String, warm: [String]) throws {
        try TestSandbox.require()
        let parent = FileManager.default.temporaryDirectory.path(percentEncoded: false)
        let base = parent.hasSuffix("/") ? String(parent.dropLast()) : parent
        let gone = "\(TemporaryFolder.goneMark)\(UUID().uuidString)"
        let folder = "\(base)/bifrost-test-\(UUID().uuidString)\(gone)"
        guard mkdir(folder, 0o700) == 0 else { throw Failure(step: "mkdir", code: errno) }
        path = "\(folder)/\(name)"
        try text.write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        try Self.start(path, warm)
    }

    // Links the script in at the path, in place of whatever was there.
    package func link(at target: String) throws {
        if unlink(target) != 0, errno != ENOENT { throw Failure(step: "unlink", code: errno) }
        guard Darwin.link(path, target) == 0 else { throw Failure(step: "link", code: errno) }
    }

    // CleanSpawn gives the script nothing of the test process but its pipes, which go once it's
    // been reaped.
    private static func start(_ path: String, _ arguments: [String]) throws {
        let child: SpawnedChild
        do {
            child = try CleanSpawn.start(path, arguments: arguments)
        } catch {
            throw Failure(step: error.step, code: error.code)
        }
        defer { for end in [child.stdin, child.stdout, child.stderr] { close(end) } }
        var status: Int32 = 0
        while waitpid(child.pid, &status, 0) < 0 {
            guard errno == EINTR else { throw Failure(step: "waitpid", code: errno) }
        }
        guard status == 0 else { throw Failure(step: "warm run", code: status) }
    }
}
