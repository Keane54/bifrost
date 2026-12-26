import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostFoundation

// The long-lived line channel with real children (/bin/sh -c, /usr/bin/perl -e, /bin/cat,
// /bin/sleep, /usr/bin/yes) in the test sandbox. The channel's waits all end on a cancel, and
// exit() kills the child when it's cancelled, so the suite's time limit always ends a test.

private let lineLimit = 1_048_576

private func shell(_ script: String) async throws -> ProcessChannel {
    try await ProcessChannel.start(
        "/bin/sh", arguments: ["-c", script], outboxLines: 4, stderrTail: 8192)
}

private func perl(_ script: String) async throws -> ProcessChannel {
    try await ProcessChannel.start(
        "/usr/bin/perl", arguments: ["-e", script], outboxLines: 4, stderrTail: 8192)
}

private func program(_ path: String, _ arguments: [String] = [], outboxLines: Int = 4)
    async throws -> ProcessChannel
{
    try await ProcessChannel.start(
        path, arguments: arguments, outboxLines: outboxLines, stderrTail: 8192)
}

private func bytes(_ text: String) -> [UInt8] { Array(text.utf8) }

// The child's user and system CPU time. The kernel counts it in Mach time units.
private func cpuTime(of pid: pid_t) -> Duration? {
    guard let usage = resourceUsage(of: pid) else { return nil }
    var base = mach_timebase_info_data_t()
    mach_timebase_info(&base)
    let ticks = usage.ri_user_time + usage.ri_system_time
    return .nanoseconds(Int64(ticks * UInt64(base.numer) / UInt64(base.denom)))
}

@Suite("process channel", .testTimeLimit, .tags(.realProcess))
struct ProcessChannelTests {
    // The tests start real programs.
    init() throws { try TestSandbox.require() }

    // T1e
    @Test func linesComeInOrderAndAPartialLastLineIsDropped() async throws {
        let channel = try await shell(#"printf 'a\nb\nc'"#)
        try await expectEqual(channel.nextLine(limit: lineLimit), bytes("a"))
        try await expectEqual(channel.nextLine(limit: lineLimit), bytes("b"))
        #expect(try await channel.nextLine(limit: lineLimit) == nil)
        await expectEqual(channel.exit(), .exited(0))
    }

    // The child can't write the rest while nobody reads, so it's still there to be killed.
    @Test func aLineOverTheLimitThrows() async throws {
        let channel = try await perl(#"print "x" x (5 * 1024 * 1024);"#)
        await #expect(throws: ChannelReadError.lineTooLong) {
            _ = try await channel.nextLine(limit: 1_048_576)
        }
        channel.kill()
        await expectEqual(channel.exit(), .signalled(SIGKILL))
    }

    @Test func anUnreadChildIsHeldByThePipe() async throws {
        let channel = try await program("/usr/bin/yes")
        try await expectEqual(channel.nextLine(limit: lineLimit), bytes("y"))
        let before = try #require(cpuTime(of: channel.pid))
        try await Task.sleep(for: .milliseconds(300))
        let after = try #require(cpuTime(of: channel.pid))
        #expect(after - before < .milliseconds(20))
        channel.kill()
        await expectEqual(channel.exit(), .signalled(SIGKILL))
    }

    @Test func offerRefusesWhenTheOutboxIsFull() async throws {
        let channel = try await program("/bin/cat", outboxLines: 2)
        #expect(channel.offer(bytes("one")))
        #expect(channel.offer(bytes("two")))
        #expect(!channel.offer(bytes("three")))
        let pump = Task { try await channel.pumpOutbox() }
        try await expectEqual(channel.nextLine(limit: lineLimit), bytes("one"))
        try await expectEqual(channel.nextLine(limit: lineLimit), bytes("two"))
        channel.closeOutbox()
        try await ended(pump)
        #expect(try await channel.nextLine(limit: lineLimit) == nil)
        await expectEqual(channel.exit(), .exited(0))
    }

    // A waiting send keeps its place, so an offer behind it is refused even once there's room.
    @MainActor
    @Test func sendWaitsForRoom() async throws {
        let channel = try await program("/bin/cat", outboxLines: 2)
        #expect(channel.offer(bytes("one")))
        #expect(channel.offer(bytes("two")))
        let send = Task { await channel.send(bytes("three")) }
        try #require(await waitUntil { channel.waitingSenders == 1 })
        #expect(!channel.offer(bytes("four")))
        let pump = Task { try await channel.pumpOutbox() }
        #expect(await ended(send))
        for line in ["one", "two", "three"] {
            try await expectEqual(channel.nextLine(limit: lineLimit), bytes(line))
        }
        channel.closeOutbox()
        try await ended(pump)
        #expect(try await channel.nextLine(limit: lineLimit) == nil)
        await expectEqual(channel.exit(), .exited(0))
    }

    // Had the broken pipe raised SIGPIPE, this process wouldn't be here to finish the test.
    @Test func aChildThatClosedStdinGivesBrokenPipe() async throws {
        let channel = try await shell("exec 0<&-; exec /bin/sleep 60")
        #expect(channel.offer([UInt8](repeating: 0x78, count: 1_048_576)))
        await #expect(throws: ChannelWriteError.brokenPipe) { try await channel.pumpOutbox() }
        #expect(!channel.offer(bytes("late")))
        channel.kill()
        await expectEqual(channel.exit(), .signalled(SIGKILL))
    }

    @Test func killEndsTheChild() async throws {
        let channel = try await program("/bin/sleep", ["60"])
        #expect(channel.kill())
        channel.kill()
        await expectEqual(channel.exit(), .signalled(SIGKILL))
    }

    // Once the child is reaped its pid can belong to another process, so nothing goes to it. A
    // kill that reached the system would fail with ESRCH and give false too, so the test also
    // checks that errno stays 0, which only a kill that makes no call at all leaves.
    @Test func aKillAfterTheReapDoesNothing() async throws {
        let channel = try await shell("exit 3")
        await expectEqual(channel.exit(), .exited(3))
        errno = 0
        let sent = channel.kill()
        let code = errno
        #expect(!sent)
        expectEqual(code, 0)
    }

    // Dropping the channel kills a child that's still running and reaps it. A zombie still
    // answers kill(pid, 0), so ESRCH means the child is both dead and reaped.
    @MainActor
    @Test func droppingTheChannelKillsAndReapsTheChild() async throws {
        let pid = try await startAndDrop()
        try #require(await waitUntil { kill(pid, 0) == -1 && errno == ESRCH })
    }

    // Starts a long sleep and lets go of its channel, giving back the pid.
    private func startAndDrop() async throws -> pid_t {
        let channel = try await program("/bin/sleep", ["60"])
        return channel.pid
    }

    @Test func footprintReadsTheChild() async throws {
        let channel = try await perl(
            #"my $s = "x" x (64 * 1024 * 1024); $| = 1; print "ready\n"; <STDIN>;"#)
        try await expectEqual(channel.nextLine(limit: lineLimit), bytes("ready"))
        let footprint = try #require(channel.footprint())
        #expect(footprint > 48 * 1024 * 1024)
        channel.closeOutbox()
        await expectEqual(channel.exit(), .exited(0))
        // A read of the reaped pid would fail and give nil too, so errno shows that none ran.
        errno = 0
        let after = channel.footprint()
        let code = errno
        #expect(after == nil)
        expectEqual(code, 0)
    }

    // The child holds 64 MB and spends at least 50 ms of its own CPU time before it says ready,
    // then waits on stdin, so its CPU time stays put while the test reads it twice.
    @Test func usageGivesFootprintAndCPUTime() async throws {
        let channel = try await perl(
            #"my $s = "x" x (64 * 1024 * 1024); my $u = (times)[0]; "#
                + #"1 while (times)[0] - $u < 0.05; $| = 1; print "ready\n"; <STDIN>;"#)
        try await expectEqual(channel.nextLine(limit: lineLimit), bytes("ready"))
        let usage = try #require(channel.usage())
        #expect(usage.footprint > 48 * 1024 * 1024)
        #expect(usage.cpuTime >= .milliseconds(50))
        let kernel = try #require(cpuTime(of: channel.pid))
        #expect(max(usage.cpuTime - kernel, kernel - usage.cpuTime) < .milliseconds(1))
        channel.closeOutbox()
        await expectEqual(channel.exit(), .exited(0))
        #expect(channel.usage() == nil)
    }

    @Test func stderrKeepsItsTail() async throws {
        let channel = try await perl(#"printf STDERR "line %05d\n", $_ for 1 .. 10000;"#)
        await expectEqual(channel.exit(), .exited(0))
        let tail = channel.stderrTail
        #expect(tail.utf8.count <= 8192)
        #expect(tail.hasSuffix("line 10000\n"))
    }

    // A cancelled read gives nil, a cancelled send false, and a cancelled pump closes stdin.
    @MainActor
    @Test func aCancelEndsTheWaits() async throws {
        let channel = try await program("/bin/cat", outboxLines: 1)
        let read = Task { try await channel.nextLine(limit: lineLimit) }
        #expect(channel.offer(bytes("one")))
        let send = Task { await channel.send(bytes("two")) }
        try #require(await waitUntil { channel.waitingSenders == 1 })
        send.cancel()
        await expectEqual(ended(send), false)
        read.cancel()
        #expect(try await ended(read) == nil)
        let pump = Task { try await channel.pumpOutbox() }
        try await expectEqual(channel.nextLine(limit: lineLimit), bytes("one"))
        pump.cancel()
        try await ended(pump)
        #expect(!channel.offer(bytes("three")))
        #expect(try await channel.nextLine(limit: lineLimit) == nil)
        await expectEqual(channel.exit(), .exited(0))
    }

    @Test func aCancelledExitKillsTheChild() async throws {
        let channel = try await program("/bin/sleep", ["60"])
        let exit = Task { await channel.exit() }
        exit.cancel()
        await expectEqual(ended(exit), .signalled(SIGKILL))
    }
}
