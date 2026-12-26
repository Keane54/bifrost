import BifrostSessions
import BifrostTestSupport
import Darwin
import Foundation
import Testing

@testable import BifrostApp
@testable import BifrostFoundation

// Each way Bifrost starts a program, and two more that say what keeps the lock from its children.
enum ChildWay: String, CaseIterable, Codable, Sendable {
    // The Claude runs, git, gh and the module jobs.
    case runner
    // The module host.
    case channel
    // The chats, which fork first.
    case terminal
    // A posix_spawn that hands on every descriptor that doesn't close on exec, as code that isn't
    // Bifrost's own might, so only the lock's close-on-exec flag keeps it back.
    case plain
    // The same with that flag taken off, which no code does. It shows that a child would hold the
    // lock if it got it, so the others passing means something.
    case leaking

    static let bifrosts: [ChildWay] = [.runner, .channel, .terminal, .plain]
}

// Another copy of Bifrost in a process of its own, which takes the modules' lock as the app does,
// starts a child in each way it's told to, and then waits to be killed. The children go on after
// it, ignoring the hang-up a terminal sends as its owner ends, until stopChildren or for a minute.
@MainActor
struct OtherCopy {
    let pid: pid_t
    let children: [ChildWay: pid_t]
    private let process: Task<Void, Never>

    // marks is a folder where the copy and each of its children say they're up.
    static func start(support: URL, marks: URL, children ways: [ChildWay] = []) async throws
        -> OtherCopy
    {
        try TestSandbox.require()
        try FileManager.default.createDirectory(at: marks, withIntermediateDirectories: true)
        let folder = marks.path(percentEncoded: false)
        let process = Task {
            await run(support: support.path(percentEncoded: false), marks: folder, ways: ways)
        }
        // The copy says so last, once its children have.
        await waitUntil { mark("copy", in: folder) != nil }
        let children = try ways.map { way in (way, try #require(mark(way.rawValue, in: folder))) }
        return OtherCopy(
            pid: try #require(mark("copy", in: folder)),
            children: Dictionary(uniqueKeysWithValues: children), process: process)
    }

    // Kills the copy as a crash would end it, and waits until its process has gone.
    func kill() async {
        Darwin.kill(pid, SIGKILL)
        await process.value
    }

    func isRunning(_ way: ChildWay) -> Bool {
        children[way].map { Darwin.kill($0, 0) == 0 } ?? false
    }

    func stopChildren() {
        for child in children.values { Darwin.kill(child, SIGKILL) }
    }

    nonisolated private static func mark(_ name: String, in folder: String) -> pid_t? {
        (try? String(contentsOfFile: "\(folder)/\(name)", encoding: .utf8)).flatMap {
            pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    nonisolated private static func run(support: String, marks: String, ways: [ChildWay]) async {
        await #expect(processExitsWith: .signal(SIGKILL)) { [support, marks, ways] in
            let lock = try await ModulesLock.take(
                in: URL(filePath: support, directoryHint: .isDirectory))
            var started: [any Sendable] = []
            for way in ways {
                started.append(
                    try await OtherCopy.child(
                        way, mark: "\(marks)/\(way.rawValue)", lock: lock.descriptor))
            }
            let up = await waitUntil {
                ways.allSatisfy { OtherCopy.mark($0.rawValue, in: marks) != nil }
            }
            guard up else { return }
            try "\(getpid())".write(toFile: "\(marks)/copy", atomically: true, encoding: .utf8)
            try await Task.sleep(for: testWaitLimit)
            withExtendedLifetime((lock, started)) {}
        }
    }

    // Starts the child, and gives whatever has to stay around for it to go on.
    nonisolated private static func child(_ way: ChildWay, mark: String, lock: Int32)
        async throws -> any Sendable
    {
        let script =
            "trap '' HUP; echo $$ > \"$0.new\"; /bin/mv \"$0.new\" \"$0\"; exec /bin/sleep 60"
        let arguments = ["-c", script, mark]
        switch way {
        case .runner:
            return Task {
                await ProcessRunner().run(Command("/bin/sh", arguments, timeout: testWaitLimit))
            }
        case .channel:
            return try await ProcessChannel.start(
                "/bin/sh", arguments: arguments, outboxLines: 1, stderrTail: 0)
        case .terminal:
            return try SystemPTYSpawner().spawn(
                program: "/bin/sh", arguments: arguments, environment: [:], directory: "/",
                size: TerminalSize(cols: 80, rows: 24))
        case .plain:
            return try spawn(arguments, sparing: lock)
        case .leaking:
            expectEqual(fcntl(lock, F_SETFD, 0), 0)
            return try spawn(arguments, sparing: lock)
        }
    }

    // Every descriptor but the lock's closes on exec first, so the child can't hold up the test by
    // keeping a pipe of the test runner's open.
    nonisolated private static func spawn(_ arguments: [String], sparing lock: Int32) throws
        -> pid_t
    {
        for file in 3..<min(getdtablesize(), 4096) where file != lock {
            let flags = fcntl(file, F_GETFD)
            if flags >= 0, flags & FD_CLOEXEC == 0 { _ = fcntl(file, F_SETFD, FD_CLOEXEC) }
        }
        let argv = (["/bin/sh"] + arguments).map { strdup($0) } + [nil]
        defer { for argument in argv { free(argument) } }
        let environment: [UnsafeMutablePointer<CChar>?] = [nil]
        var pid: pid_t = 0
        let code = posix_spawn(&pid, "/bin/sh", nil, nil, argv, environment)
        guard code == 0 else { throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EPERM) }
        return pid
    }
}
