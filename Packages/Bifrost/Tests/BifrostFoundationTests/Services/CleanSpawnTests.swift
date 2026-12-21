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

@Suite("clean spawn", .testTimeLimit, .tags(.realProcess))
struct CleanSpawnTests {
    // The tests start real programs.
    init() throws { try TestSandbox.require() }

    @Test func theAttributesResetSignalsAndSetUtility() throws {
        let attributes = try CleanSpawn.attributes(qos: QOS_CLASS_UTILITY)
        attributes.withPointer { pointer in
            var flags: Int16 = 0
            #expect(posix_spawnattr_getflags(pointer, &flags) == 0)
            #expect(
                Int32(flags)
                    == POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK)
            var defaults = sigset_t()
            #expect(posix_spawnattr_getsigdefault(pointer, &defaults) == 0)
            for number in [SIGPIPE, SIGTERM, SIGUSR1] {
                #expect(sigismember(&defaults, number) == 1)
            }
            var mask = sigset_t()
            sigfillset(&mask)
            #expect(posix_spawnattr_getsigmask(pointer, &mask) == 0)
            #expect(mask == 0)
            var qos = QOS_CLASS_UNSPECIFIED
            #expect(posix_spawnattr_get_qos_class_np(pointer, &qos) == 0)
            #expect(qos == QOS_CLASS_UTILITY)
        }
    }

    // I1: a descriptor without FD_CLOEXEC would reach a plain spawn's child.
    @Test func aChildGetsOnlyTheThreeDescriptors() async throws {
        let canary = open("/dev/null", O_RDONLY)
        try #require(canary >= 0)
        defer { close(canary) }
        #expect(fcntl(canary, F_GETFD) & FD_CLOEXEC == 0)
        let channel = try await perl(
            #"my @open = grep { open my $f, "<&=", $_ } 3 .. 1023; "#
                + #"print @open ? "@open" : "none", "\n";"#)
        #expect(try await lines(of: channel) == ["none"])
        #expect(await channel.exit() == .exited(0))
    }

    @Test func aChildStartsWithDefaultSignalsAndNoEnvironment() async throws {
        let channel = try await startIgnoringSIGPIPE(
            #"use POSIX; my $old = POSIX::SigAction->new; POSIX::sigaction(SIGPIPE, undef, $old); "#
                + #"print $old->handler, "\n", scalar(keys %ENV), "\n";"#)
        #expect(try await lines(of: channel) == ["DEFAULT", "0"])
        #expect(await channel.exit() == .exited(0))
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
        let script =
            #"use Time::HiRes qw(time); $| = 1; my $end = time + 0.2; 1 while time < $end; "#
            + #"print "spun\n"; <STDIN>;"#
        let child = try CleanSpawn.start(
            "/usr/bin/perl", arguments: ["-e", script], qos: QOS_CLASS_BACKGROUND)
        let channel = ProcessChannel(child, outboxLines: 4, stderrTail: 8192)
        #expect(try await channel.nextLine(limit: lineLimit) == Array("spun".utf8))
        let usage = try #require(resourceUsage(of: channel.pid))
        #expect(usage.ri_cpu_time_qos_background > 0)
        // The kernel can charge the child's first few microseconds at this process's own QoS
        // before the spawn's takes hold, which a plain C program spawning the same way shows too:
        // 97 to 276 units in 3 of 600 children against about 864,000 at background for a 20 ms
        // spin, and 75 here once. So each other bucket may hold up to a hundredth of the
        // background time rather than nothing, which is hundreds of times what the start has been
        // seen to charge and still a hundred times below a child that ignored its QoS, whose time
        // would all be at the clamp.
        let stray = usage.ri_cpu_time_qos_background / 100
        #expect(usage.ri_cpu_time_qos_utility <= stray)
        #expect(usage.ri_cpu_time_qos_default <= stray)
        #expect(usage.ri_cpu_time_qos_user_initiated <= stray)
        #expect(usage.ri_cpu_time_qos_user_interactive <= stray)
        channel.closeOutbox()
        #expect(await channel.exit() == .exited(0))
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
