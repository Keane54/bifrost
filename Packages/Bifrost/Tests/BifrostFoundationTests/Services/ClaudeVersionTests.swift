import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

// The version check of Claude Code: the run of claude --version, the parse of its output and the
// compare with the minimum. The fake runner runs no program.

private func check(
    _ result: ExecResult, minimum: ClaudeCodeVersion = ClaudeVersionCheck.liveMinimum
)
    async -> (ClaudeVersionCheck, [Command])
{
    let runs = FakeRunner(result)
    let check = await ClaudeVersion.check(runs.claude(), minimum: minimum)
    return (check, runs.commands)
}

@Suite("The version check of Claude Code")
struct ClaudeVersionTests {
    @Test func theLiveMinimumIs2_1_329() {
        expectEqual(ClaudeVersionCheck.liveMinimum, "2.1.329")
    }

    @Test func theMentionsMinimumIs2_1_299() {
        expectEqual(ClaudeVersionCheck.mentionsMinimum, "2.1.299")
    }

    @Test func theCheckRunsVersionWithA5SecondLimit() async {
        let (_, calls) = await check(ExecResult(.exited(0), stdout: "2.1.329 (Claude Code)\n"))
        expectEqual(
            calls,
            [
                Command(
                    FakeRunner.claudePath, ["--version"], environment: [:], timeout: .seconds(5),
                    killSignal: .kill)
            ])
    }

    @Test func anOlderVersionIsNotOk() async {
        let (result, _) = await check(ExecResult(.exited(0), stdout: "2.1.328 (Claude Code)\n"))
        expectEqual(result, ClaudeVersionCheck(version: "2.1.328", ok: false, minimum: "2.1.329"))
    }

    @Test func theMinimumAndANewerVersionAreOk() async {
        let (same, _) = await check(ExecResult(.exited(0), stdout: "2.1.329 (Claude Code)\n"))
        expectEqual(same, ClaudeVersionCheck(version: "2.1.329", ok: true, minimum: "2.1.329"))
        let (newer, _) = await check(ExecResult(.exited(0), stdout: "2.10.0 (Claude Code)\n"))
        #expect(newer.ok)
    }

    @Test func theCheckUsesTheGivenMinimum() async {
        let (result, _) = await check(
            ExecResult(.exited(0), stdout: "2.1.200 (Claude Code)\n"), minimum: "2.1.281")
        expectEqual(result, ClaudeVersionCheck(version: "2.1.200", ok: false, minimum: "2.1.281"))
    }

    @Test(arguments: [
        ExecResult(.exited(1), stdout: "2.1.300 (Claude Code)", stderr: "x"),
        ExecResult(.timedOut, stdout: "2.1.300 (Claude Code)"),
        ExecResult(.notStarted, stderr: "Cannot start claude."),
        ExecResult(.exited(0), stdout: "hello"),
    ])
    func aFailedRunOrOddTextGivesNoVersion(_ run: ExecResult) async {
        let (result, _) = await check(run)
        // Only a claude that didn't start counts as missing.
        expectEqual(
            result,
            ClaudeVersionCheck(
                version: nil, ok: false, minimum: "2.1.329", missing: run.end == .notStarted))
    }

    // A job gives its own folder, as a version manager can pick a claude by the folder.
    @Test func theCheckRunsInTheGivenFolder() async {
        let runs = FakeRunner(ExecResult(.exited(0), stdout: "2.1.299 (Claude Code)\n"))
        _ = await ClaudeVersion.check(runs.claude(), minimum: "2.1.299", directory: "/jobs/a")
        expectEqual(runs.commands.map(\.directory), ["/jobs/a"])
    }

    // Only the number that claude prints about itself counts, so a wrapper that prints another
    // program's version first can't make an old claude look new.
    @Test func theParseTakesOnlyTheVersionOfClaudeCode() {
        expectEqual(
            ClaudeCodeVersion(printedIn: "Now using node v22.11.0\n2.1.329 (Claude Code)\n"),
            "2.1.329")
        expectEqual(
            ClaudeCodeVersion(printedIn: "v10.20.30 (Claude Code)\n"),
            ClaudeCodeVersion(10, 20, 30))
        for text in [
            "2.1.300", "v22.11.0\n", "2.1.300 (Node)", "2.1.300-beta (Claude Code)",
            "2.1.300\n(Claude Code)", "2.1 (Claude Code)", "hello",
        ] {
            #expect(ClaudeCodeVersion(printedIn: text) == nil, "\(text)")
        }
        // A zero at the start of a part changes nothing.
        expectEqual(ClaudeCodeVersion(printedIn: "2.01.3 (Claude Code)"), "2.1.3")
        // A part that is too large for an Int gives no version, so the check is not ok.
        #expect(ClaudeCodeVersion(printedIn: "2.1.99999999999999999999 (Claude Code)") == nil)
    }

    @Test func theParseReadsOnlyASCIIDigits() {
        // Arabic-Indic digits are digits for Unicode, but a version has ASCII digits only.
        let digits = "\u{0662}.\u{0661}.\u{0662} (Claude Code)"
        #expect(ClaudeCodeVersion(printedIn: digits) == nil)
    }

    @Test func versionsComparePartByPartAsNumbers() {
        let versions: [ClaudeCodeVersion] = ["2.1.318", "2.1.281", "2.10.0", "2.9.9", "2.1.9"]
        expectEqual(versions.sorted(), ["2.1.9", "2.1.281", "2.1.318", "2.9.9", "2.10.0"])
        expectEqual(ClaudeCodeVersion(2, 1, 281), "2.1.281")
        expectEqual(ClaudeCodeVersion(2, 1, 329).description, "2.1.329")
    }
}
