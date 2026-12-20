import BifrostTestSupport
import Darwin
import Foundation
import Testing

@testable import BifrostFoundation

// What polling costs a process while nothing changes, a measurement rather than part of the
// suite. It only runs when FOLDER_POLL_COST_SECONDS gives how long each phase lasts. The phases:
// nothing watched, one dev module's folder watched as the app watches it (every source, a
// one-second poll), four folders, then nothing again. Each phase prints the process's CPU time
// and wakeups over it, from proc_pid_rusage, with the poll's ticks and the looks, and a last line
// gives the CPU time of one look at one folder, from a few thousand looks in a row.

private struct Usage {
    var cpu: Duration
    var interruptWakeups: UInt64
    var idleWakeups: UInt64

    static var now: Usage {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
            }
        }
        guard result == 0 else { return Usage(cpu: .zero, interruptWakeups: 0, idleWakeups: 0) }
        return Usage(
            cpu: MachTime.duration(ticks: info.ri_user_time &+ info.ri_system_time),
            interruptWakeups: info.ri_interrupt_wkups, idleWakeups: info.ri_pkg_idle_wkups)
    }
}

private func milliseconds(_ duration: Duration) -> Double {
    duration / .milliseconds(1)
}

@MainActor
@Suite(
    "Folder poll cost", .serialized, .timeLimit(.minutes(20)), .tags(.timing),
    .enabled(
        if: ProcessInfo.processInfo.environment["FOLDER_POLL_COST_SECONDS"] != nil,
        "Only for measuring the poll"))
struct FolderPollCostTests {
    @Test func idleCost() async throws {
        let seconds = Int(ProcessInfo.processInfo.environment["FOLDER_POLL_COST_SECONDS"] ?? "")
        let span = Duration.seconds(try #require(seconds))
        let root = try TemporaryFolder()
        defer { root.remove() }
        var folders: [String] = []
        for index in 0..<4 {
            let folder = root.appending("module-\(index)/dist")
            try FileManager.default.createDirectory(
                atPath: folder, withIntermediateDirectories: true)
            for name in ["module.js", "bifrost-module.json", "sample-data.json"] {
                try Data("\(name)".utf8).write(to: URL(filePath: "\(folder)/\(name)"))
            }
            folders.append(folder)
        }
        let names: Set<String> = [
            "module.js", "bifrost-module.json", "sample-data.json", "bifrost-publication.json",
        ]

        let poll = FolderPoll()
        let watcher = FolderWatcher(poll: poll)
        defer { watcher.stop() }
        for (phase, count) in [("idle", 0), ("one", 1), ("four", 4), ("idle again", 0)] {
            watcher.watch(Set(folders.prefix(count)), names: names) { _, _ in }
            try await Task.sleep(for: .seconds(2))
            let (before, ticks, looks) = (Usage.now, poll.ticks, watcher.counts.looks)
            try await Task.sleep(for: span)
            let after = Usage.now
            print(
                "FOLDER_POLL_COST phase=\(phase) folders=\(count) seconds=\(seconds ?? 0)"
                    + " cpu_ms=\(milliseconds(after.cpu - before.cpu))"
                    + " interrupt_wakeups=\(after.interruptWakeups - before.interruptWakeups)"
                    + " idle_wakeups=\(after.idleWakeups - before.idleWakeups)"
                    + " ticks=\(poll.ticks - ticks) looks=\(watcher.counts.looks - looks)")
        }

        // The CPU time of one look at one folder: a hint and a wait for the queue, many times.
        watcher.watch([folders[0]], names: names) { _, _ in }
        let rounds = 5_000
        let before = Usage.now
        for _ in 0..<rounds {
            watcher.hint()
            watcher.drain()
        }
        let after = Usage.now
        let look = milliseconds(after.cpu - before.cpu) * 1000 / Double(rounds)
        print("FOLDER_POLL_COST look_us=\(look) rounds=\(rounds)")
    }
}
