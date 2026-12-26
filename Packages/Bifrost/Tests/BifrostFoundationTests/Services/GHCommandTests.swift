import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostFoundation

// The gh command. gh is a FakeRunner: no gh runs.
@Suite("the gh command")
struct GHCommandTests {
    // gh gets the env of the claude runs with the fixed values, and the given folder as its
    // current folder. The fixed values win over the values of the env.
    @Test func ghRunsInItsFolderAndAsksNothing() async throws {
        let folder = URL(filePath: "/nonexistent/gh/runs", directoryHint: .isDirectory)
        let runner = FakeRunner(ExecResult(.exited(0), stdout: "ok"))
        let gh = GHCommand(
            path: "gh", environment: ["PATH": "/opt/bin:/usr/bin", "GH_PROMPT_DISABLED": "0"],
            folder: folder, runner: runner)
        let result = await gh.run(["api", "rate_limit"])
        expectEqual(result.stdout, "ok")
        let command = try #require(runner.commands.first)
        expectEqual(command.executable, "gh")
        expectEqual(command.arguments, ["api", "rate_limit"])
        expectEqual(command.directory, folder.path(percentEncoded: false))
        expectEqual(
            command.environment,
            [
                "PATH": "/opt/bin:/usr/bin", "GH_PROMPT_DISABLED": "1",
                "GH_NO_UPDATE_NOTIFIER": "1", "CLICOLOR_FORCE": "0", "GH_HOST": "github.com",
            ])
        expectEqual(command.timeout, GHCommand.timeout)
        expectEqual(command.outputLimit, GHCommand.outputLimit)
        #expect(command.input == nil)
        #expect(command.waitsForEnd)
        #expect(!command.keepsStdoutBytes)
    }

    // A shell setting can't turn gh's output into coloured text: CLICOLOR_FORCE is 0 whatever the
    // env says, and GH_FORCE_TTY is dropped.
    @Test func aShellSettingCantColourTheOutput() throws {
        let runner = FakeRunner(ExecResult(.exited(0)))
        let gh = GHCommand(
            path: "gh", environment: ["CLICOLOR_FORCE": "1", "GH_FORCE_TTY": "120", "PATH": "/bin"],
            folder: URL(filePath: "/nonexistent/gh", directoryHint: .isDirectory), runner: runner)
        expectEqual(gh.environment["CLICOLOR_FORCE"], "0")
        #expect(gh.environment["GH_FORCE_TTY"] == nil)
        expectEqual(gh.environment["PATH"], "/bin")
    }

    // Links and clones are for github.com, so a GH_HOST in the shell can't send a call elsewhere.
    @Test func aShellSettingCantChangeTheServer() async throws {
        let runner = FakeRunner(ExecResult(.exited(0)))
        let gh = GHCommand(
            path: "gh", environment: ["GH_HOST": "ghe.example.com", "PATH": "/bin"],
            folder: URL(filePath: "/nonexistent/gh", directoryHint: .isDirectory), runner: runner)
        _ = await gh.run(["api", "user"])
        expectEqual(runner.commands.first?.environment?["GH_HOST"], "github.com")
    }

    // A call can give gh its stdin, a time limit and an output limit of its own, and keep its
    // stdout as bytes.
    @Test func aCallGivesItsInputAndItsLimits() async throws {
        let runner = FakeRunner(ExecResult(.exited(0)))
        let gh = GHCommand(
            path: "gh", environment: [:],
            folder: URL(filePath: "/nonexistent/gh", directoryHint: .isDirectory), runner: runner)
        _ = await gh.run(
            ["api", "graphql", "--input", "-"], input: Data("{}".utf8), timeout: .seconds(120),
            outputLimit: 16, keepsBytes: true)
        let command = try #require(runner.commands.first)
        expectEqual(command.input, Data("{}".utf8))
        expectEqual(command.timeout, .seconds(120))
        expectEqual(command.outputLimit, 16)
        #expect(command.waitsForEnd)
        #expect(command.keepsStdoutBytes)
    }
}
