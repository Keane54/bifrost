import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import BifrostFoundation
@testable import BifrostSessions

// Which account pays for the runs of Bifrost (docs/behaviour/process.md, "Which account pays").
@Suite("the account that pays", .testTimeLimit)
struct ClaudeAccountTests {
    private static let shell = ["PATH": "/login", "ANTHROPIC_API_KEY": "sk-test"]

    // A claude that answers the check with this sign-in method, or with nothing.
    private static func runner(_ method: String?) -> FakeRunner {
        FakeRunner { command in
            guard command.arguments == ["auth", "status", "--json"] else {
                return ExecResult(.exited(0))
            }
            guard let method else { return ExecResult(.exited(1), stderr: "unknown command") }
            return ExecResult(
                .exited(method == "none" ? 1 : 0),
                stdout: #"{"loggedIn":\#(method != "none"),"authMethod":"\#(method)"}"#)
        }
    }

    // With a plan, no kind of run gets the key of the shell: the lists, a new session, a print
    // run, a chat, and the runner of the plugin commands, which shares the account.
    @Test @MainActor func withAPlanNoRunGetsTheKey() async throws {
        let runner = Self.runner("claude.ai")
        let claude = ClaudeRunner(path: "/c", baseEnvironment: Self.shell, runner: runner)
        await claude.checkAccount()
        for arguments in [["agents", "--json"], ["--bg", "--name", "x", "go"], ["-p", "go"]] {
            _ = await claude.run(arguments)
        }
        let plugins = ClaudeRunner(
            path: "/c", baseEnvironment: Self.shell, runner: runner, account: claude.account)
        _ = await plugins.run(["plugin", "list", "--json"])
        #expect(runner.commands.count == 5)
        #expect(runner.commands.allSatisfy { $0.environment?["ANTHROPIC_API_KEY"] == nil })
        #expect(runner.commands.allSatisfy { $0.environment?["PATH"] == "/login" })
        #expect(claude.environment(for: ["-p"])["ANTHROPIC_API_KEY"] == nil)
        let spawner = FakeSpawner()
        let ptys = PTYManager(claude: claude, spawner: spawner)
        let view: SessionID = "00000000-0000-4000-8000-0000000000a1"
        _ = try await ptys.open(
            .test(.chat(view), shortId: "0000aaaa", directory: "/tmp"),
            size: TerminalSize(cols: 100, rows: 30))
        #expect(spawner.spawns.count == 1)
        #expect(spawner.spawns.allSatisfy { $0.environment["ANTHROPIC_API_KEY"] == nil })
        #expect(claude.payer == .plan(leavesKeyOut: true))
    }

    // With only a key, the runs keep it. The check itself never has it, or it'd find the key and
    // not the plan.
    @Test func withOnlyAKeyTheRunsKeepIt() async {
        let runner = Self.runner("none")
        let claude = ClaudeRunner(path: "/c", baseEnvironment: Self.shell, runner: runner)
        await claude.checkAccount()
        _ = await claude.run(["--bg", "go"])
        #expect(runner.commands.map { $0.environment?["ANTHROPIC_API_KEY"] } == [nil, "sk-test"])
        #expect(claude.payer == .shellKey)
    }

    // A check that fails leaves the key out, and one that fails later keeps the last answer.
    @Test func aFailedCheckNeverGivesTheKeyAway() async {
        let method = Mutex<String?>(nil)
        let runner = FakeRunner { _ in
            guard let method = method.withLock({ $0 }) else { return ExecResult(.timedOut) }
            return ExecResult(.exited(1), stdout: #"{"authMethod":"\#(method)"}"#)
        }
        let claude = ClaudeRunner(path: "/c", baseEnvironment: Self.shell, runner: runner)
        #expect(claude.environment["ANTHROPIC_API_KEY"] == nil)
        await claude.checkAccount()
        #expect(claude.environment["ANTHROPIC_API_KEY"] == nil)
        #expect(claude.payer == .unknown(leavesKeyOut: true))
        method.withLock { $0 = "none" }
        await claude.checkAccount()
        #expect(claude.environment["ANTHROPIC_API_KEY"] == "sk-test")
        method.withLock { $0 = nil }
        await claude.checkAccount()
        #expect(claude.environment["ANTHROPIC_API_KEY"] == "sk-test")
        // A sign-in with a plan while Bifrost runs takes the key out from then on.
        method.withLock { $0 = "claude.ai" }
        await claude.checkAccount()
        #expect(claude.environment["ANTHROPIC_API_KEY"] == nil)
    }

    // A gateway gets its key, whatever the check says, as the plan's own token would go to it
    // otherwise. The address of the API itself is no gateway.
    @Test func aGatewayKeepsItsKey() async {
        for (address, keeps) in [
            ("https://gateway.example.com", true), ("https://api.anthropic.com", false),
            ("", false),
        ] {
            let env = Self.shell.merging(["ANTHROPIC_BASE_URL": address]) { $1 }
            let claude = ClaudeRunner(
                path: "/c", baseEnvironment: env, runner: Self.runner("claude.ai"))
            await claude.checkAccount()
            #expect((claude.environment["ANTHROPIC_API_KEY"] != nil) == keeps, "\(address)")
            #expect(claude.payer == (keeps ? .other : .plan(leavesKeyOut: true)), "\(address)")
        }
    }

    // Each sign-in, with who pays when the shell has no key and when it has one.
    private static let signIns: [(method: String?, plain: AccountPayer, keyed: AccountPayer)] = [
        ("claude.ai", .plan(leavesKeyOut: false), .plan(leavesKeyOut: true)),
        ("none", .nobody, .shellKey), ("api_key_helper", .other, .shellKey),
        ("oauth_token", .other, .shellKey),
        (nil, .unknown(leavesKeyOut: false), .unknown(leavesKeyOut: true)),
    ]

    @Test(arguments: signIns)
    func thePayerOfEachSignIn(method: String?, plain: AccountPayer, keyed: AccountPayer) async {
        for (env, payer) in [(["PATH": "/login"], plain), (Self.shell, keyed)] {
            let claude = ClaudeRunner(
                path: "/c", baseEnvironment: env, runner: Self.runner(method))
            await claude.checkAccount()
            #expect(claude.payer == payer)
        }
        // A token in the shell comes before the key.
        let token = Self.shell.merging(["ANTHROPIC_AUTH_TOKEN": "t"]) { $1 }
        let claude = ClaudeRunner(
            path: "/c", baseEnvironment: token, runner: Self.runner("oauth_token"))
        await claude.checkAccount()
        #expect(claude.payer == .other)
    }
}
