import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostFoundation

// The clean spawn with real children (/usr/bin/perl -e) in the test sandbox. Each child prints
// what it got, and the test reads that through a ProcessChannel.

private let lineLimit = 1_048_576

private func perl(_ script: String) async throws -> ProcessChannel {
    try await ProcessChannel.start(
        "/usr/bin/perl", arguments: ["-e", script], outboxLines: 4, stderrTail: 8192)
}

// Every line the child prints until stdout ends.
private func lines(of channel: ProcessChannel) async throws -> [String] {
    var lines: [String] = []
    while let line = try await channel.nextLine(limit: lineLimit) {
        lines.append(String(decoding: line, as: UTF8.self))
    }
    return lines
}

// The resource usage of a child that hasn't been reaped yet.
func resourceUsage(of pid: pid_t) -> rusage_info_v4? {
    var info = rusage_info_v4()
    let code = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
            proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
        }
    }
    return code == 0 ? info : nil
}

// A child spawned at the QoS that spins for 200 ms, says so, then waits on stdin, so its CPU time
// is all in by then, and its usage at that point.
private func spunChild(qos: qos_class_t) async throws -> rusage_info_v4 {
    let script =
        #"use Time::HiRes qw(time); $| = 1; my $end = time + 0.2; 1 while time < $end; "#
        + #"print "spun\n"; <STDIN>;"#
    let child = try CleanSpawn.start("/usr/bin/perl", arguments: ["-e", script], qos: qos)
    let channel = ProcessChannel(child, outboxLines: 4, stderrTail: 8192)
    try await expectEqual(channel.nextLine(limit: lineLimit), Array("spun".utf8))
    let usage = try #require(resourceUsage(of: channel.pid))
    channel.closeOutbox()
    await expectEqual(channel.exit(), .exited(0))
    return usage
}

// Mach time, which the usage's buckets count in, for the nanoseconds.
private func ticks(nanoseconds: UInt64) -> UInt64 {
    var info = mach_timebase_info_data_t()
    mach_timebase_info(&info)
    return nanoseconds * UInt64(info.denom) / UInt64(info.numer)
}

// The child's CPU time at every QoS but background.
private func strayTime(_ usage: rusage_info_v4) -> UInt64 {
    usage.ri_cpu_time_qos_default + usage.ri_cpu_time_qos_maintenance
        + usage.ri_cpu_time_qos_utility + usage.ri_cpu_time_qos_legacy
        + usage.ri_cpu_time_qos_user_initiated + usage.ri_cpu_time_qos_user_interactive
}

// The kernel can charge a child's first few microseconds at this process's own QoS before the
// spawn's takes hold, which a plain C program spawning the same way shows too: 97 to 276 ticks in
// 3 of 600 children, and here at most 75 in 3 of 200 children, all at the clamp's utility. A tick
// is 125/3 ns on Apple silicon, so the most seen is about 11.5 microseconds. So the time at every
// other QoS together may come to 1 ms, about 87 times that, while a child that stayed at another
// QoS would put all of its 200 ms spin there, or the 65 ms or more one has had at background on a
// loaded Mac.
private let strayAllowance = ticks(nanoseconds: 1_000_000)

// True when the child's time went to background, apart from what its start can charge elsewhere.
private func ranAtBackground(_ usage: rusage_info_v4) -> Bool {
    usage.ri_cpu_time_qos_background > 0 && strayTime(usage) <= strayAllowance
}

// Each bucket, for a message.
private func buckets(_ usage: rusage_info_v4) -> String {
    "background \(usage.ri_cpu_time_qos_background), utility \(usage.ri_cpu_time_qos_utility), "
        + "default \(usage.ri_cpu_time_qos_default), "
        + "user-initiated \(usage.ri_cpu_time_qos_user_initiated), "
        + "user-interactive \(usage.ri_cpu_time_qos_user_interactive), "
        + "maintenance \(usage.ri_cpu_time_qos_maintenance), legacy \(usage.ri_cpu_time_qos_legacy)"
}

@Suite("clean spawn", .testTimeLimit, .tags(.realProcess))
struct CleanSpawnTests {
    // The tests start real programs.
    init() throws { try TestSandbox.require() }

    @Test func theAttributesResetSignalsAndSetUtility() throws {
        let attributes = try CleanSpawn.attributes(qos: QOS_CLASS_UTILITY)
        attributes.withPointer { pointer in
            var flags: Int16 = 0
            expectEqual(posix_spawnattr_getflags(pointer, &flags), 0)
            expectEqual(
                Int32(flags),
                POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK)
            var defaults = sigset_t()
            expectEqual(posix_spawnattr_getsigdefault(pointer, &defaults), 0)
            for number in [SIGPIPE, SIGTERM, SIGUSR1] {
                expectEqual(sigismember(&defaults, number), 1)
            }
            var mask = sigset_t()
            sigfillset(&mask)
            expectEqual(posix_spawnattr_getsigmask(pointer, &mask), 0)
            expectEqual(mask, 0)
            var qos = QOS_CLASS_UNSPECIFIED
            expectEqual(posix_spawnattr_get_qos_class_np(pointer, &qos), 0)
            expectEqual(qos, QOS_CLASS_UTILITY)
        }
    }

    // I1: a descriptor without FD_CLOEXEC would reach a plain spawn's child.
    @Test func aChildGetsOnlyTheThreeDescriptors() async throws {
        let canary = open("/dev/null", O_RDONLY)
        try #require(canary >= 0)
        defer { close(canary) }
        expectEqual(fcntl(canary, F_GETFD) & FD_CLOEXEC, 0)
        let channel = try await perl(
            #"my @open = grep { open my $f, "<&=", $_ } 3 .. 1023; "#
                + #"print @open ? "@open" : "none", "\n";"#)
        try await expectEqual(lines(of: channel), ["none"])
        await expectEqual(channel.exit(), .exited(0))
    }

    @Test func aChildStartsWithDefaultSignalsAndNoEnvironment() async throws {
        let channel = try await startIgnoringSIGPIPE(
            #"use POSIX; my $old = POSIX::SigAction->new; POSIX::sigaction(SIGPIPE, undef, $old); "#
                + #"print $old->handler, "\n", scalar(keys %ENV), "\n";"#)
        try await expectEqual(lines(of: channel), ["DEFAULT", "0"])
        await expectEqual(channel.exit(), .exited(0))
    }

    // Starts the child while this process ignores SIGPIPE, for only as long as the start takes.
    private func startIgnoringSIGPIPE(_ script: String) async throws -> ProcessChannel {
        let previous = signal(SIGPIPE, SIG_IGN)
        defer { signal(SIGPIPE, previous) }
        return try await perl(script)
    }

    // M1: the child spins for 200 ms, says so, then waits on stdin, so its CPU time is all in.
    // The test wrapper clamps every child to utility, so a child that ignored the QoS it was given
    // would still run at utility. It runs at background here, below the clamp, so only the
    // attribute can put its time there.
    @Test func aChildRunsAtTheQoSItIsGiven() async throws {
        let usage = try await spunChild(qos: QOS_CLASS_BACKGROUND)
        #expect(ranAtBackground(usage), "\(buckets(usage))")
    }

    // A child left at the wrong QoS for its whole run fails the check: spawned at utility, the
    // clamp's own level, its time goes there and none of it to background.
    @Test func aChildAtTheWrongQoSFailsTheCheck() async throws {
        let usage = try await spunChild(qos: QOS_CLASS_UTILITY)
        #expect(!ranAtBackground(usage), "\(buckets(usage))")
    }

    // The allowance is on the total of every other bucket, so time spread over several of them
    // can't pass because each part would on its own.
    @Test func strayTimeHasOneBoundInTotal() {
        var usage = rusage_info_v4()
        usage.ri_cpu_time_qos_background = ticks(nanoseconds: 200_000_000)
        usage.ri_cpu_time_qos_utility = ticks(nanoseconds: 12_000)
        #expect(ranAtBackground(usage))
        let others = [
            \rusage_info_v4.ri_cpu_time_qos_utility, \.ri_cpu_time_qos_default,
            \.ri_cpu_time_qos_user_initiated, \.ri_cpu_time_qos_user_interactive,
        ]
        // Each under a hundredth of the background time, which four separate bounds let through.
        for bucket in others { usage[keyPath: bucket] = ticks(nanoseconds: 1_500_000) }
        #expect(!ranAtBackground(usage))
        // Each under the allowance on its own.
        for bucket in others { usage[keyPath: bucket] = ticks(nanoseconds: 300_000) }
        #expect(!ranAtBackground(usage))
    }

    @Test func aMissingProgramThrows() {
        #expect(throws: SpawnError(code: ENOENT, step: "posix_spawn")) {
            _ = try CleanSpawn.start("/usr/bin/bifrost-no-such-program")
        }
    }

    // The child starts in /, so a relative path is refused rather than read from there.
    @Test func aRelativePathIsRefused() {
        #expect(throws: SpawnError(code: ENOENT, step: "path")) {
            _ = try CleanSpawn.start("bin/sh")
        }
    }
}
