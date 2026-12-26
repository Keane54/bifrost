import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostFoundation

// A command's priority with a real child (/usr/bin/perl -e). The runner never hands out the pid,
// so the child writes its own once it has spun, then waits for a go file while the test reads its
// CPU time, as a child that has ended can't be read.
@MainActor
@Suite("process priority", .testTimeLimit, .tags(.realProcess))
struct ProcessPriorityTests {
    // The tests start real programs.
    init() throws { try TestSandbox.require() }

    // The test wrapper clamps every child to utility, so a child that ignored its priority would
    // still run at utility. It asks for background here, below the clamp, so only the command's
    // priority can put its time there, as in CleanSpawnTests.
    @Test func aCommandRunsAtItsPriority() async throws {
        let temp = try TemporaryFolder()
        defer { temp.remove() }
        let pidFile = temp.appending("pid")
        let goFile = temp.appending("go")
        let script =
            #"use Time::HiRes qw(time sleep); my ($pid, $go) = @ARGV; my $end = time + 0.2; "#
            + #"1 while time < $end; open(my $f, ">", "$pid.tmp") or die; print $f $$; "#
            + #"close $f; rename("$pid.tmp", $pid) or die; sleep 0.01 until -e $go;"#
        let command = Command(
            "/usr/bin/perl", ["-e", script, pidFile, goFile], timeout: .seconds(60),
            waitsForEnd: true, priority: .background)
        let run = Task { await ProcessRunner().run(command) }
        defer { run.cancel() }
        try #require(await waitUntil { fileExists(pidFile) })
        let pid = try #require(pid_t(String(contentsOfFile: pidFile, encoding: .utf8)))
        let usage = try #require(resourceUsage(of: pid))
        #expect(usage.ri_cpu_time_qos_background > 0)
        try Data().write(to: URL(fileURLWithPath: goFile))
        await expectEqual(ended(run).end, .exited(0))
    }
}
