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
    private static let check = ["auth", "status", "--json"]
    private static let start = ["--bg", "--name", "x", "go"]

    // A claude that answers the check with this sign-in method, or with nothing.
    private static func runner(_ method: String?) -> FakeRunner { runner { method } }

    // The same, with the sign-in of each moment.
    private static func runner(_ method: @escaping @Sendable () -> String?) -> FakeRunner {
        FakeRunner { command in
            guard command.arguments == check else { return ExecResult(.exited(0)) }
            guard let method = method() else {
                return ExecResult(.exited(1), stderr: "unknown command")
            }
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

    // With only a key, the runs keep it. The check, at first and again just before the run, never
    // has it, or it'd find the key and not the plan.
    @Test func withOnlyAKeyTheRunsKeepIt() async {
        let runner = Self.runner("none")
        let claude = ClaudeRunner(path: "/c", baseEnvironment: Self.shell, runner: runner)
        await claude.checkAccount()
        _ = await claude.run(["--bg", "go"])
        #expect(
            runner.commands.map { $0.environment?["ANTHROPIC_API_KEY"] } == [nil, nil, "sk-test"])
        #expect(claude.payer == .shellKey)
    }

    // The key was let in, the user signs in with a plan, and the next check fails. What was true
    // before says nothing now, so the key stays out, and the run that would have had it doesn't
    // start. Once a check works again, the runs go on.
    @Test(arguments: ["none", "api_key"])
    func aCheckThatFailsLaterTakesTheKeyOutAgain(before: String) async {
        let method = Mutex<String?>(before)
        let runner = Self.runner { method.withLock { $0 } }
        let claude = ClaudeRunner(path: "/c", baseEnvironment: Self.shell, runner: runner)
        #expect(claude.environment["ANTHROPIC_API_KEY"] == nil)
        await claude.checkAccount()
        #expect(claude.environment["ANTHROPIC_API_KEY"] == "sk-test")
        method.withLock { $0 = nil }
        await claude.checkAccount()
        #expect(claude.environment["ANTHROPIC_API_KEY"] == nil)
        #expect(claude.payer == .unknown(leavesKeyOut: true))
        for arguments in [Self.start, ["-p", "go"]] {
            #expect(await claude.run(arguments).end == .notStarted)
        }
        #expect(runner.commands.allSatisfy { $0.arguments == Self.check })
        method.withLock { $0 = "none" }
        #expect(await claude.run(Self.start).succeeded)
        #expect(runner.commands.last?.environment?["ANTHROPIC_API_KEY"] == "sk-test")
    }

    // A plan that's known stays known when a later check fails, and its runs start.
    @Test func aPlanOutlivesAFailedCheck() async {
        let method = Mutex<String?>("claude.ai")
        let runner = Self.runner { method.withLock { $0 } }
        let claude = ClaudeRunner(path: "/c", baseEnvironment: Self.shell, runner: runner)
        await claude.checkAccount()
        method.withLock { $0 = nil }
        await claude.checkAccount()
        #expect(claude.payer == .plan(leavesKeyOut: true))
        #expect(await claude.run(Self.start).succeeded)
        #expect(runner.commands.last?.environment?["ANTHROPIC_API_KEY"] == nil)
    }

    // A sign-in this version has no name for never lets the key in. The agent is signed in
    // without the key, so its runs start and use that sign-in.
    @Test func aSignInWithAnUnknownNameLeavesTheKeyOut() async {
        let runner = Self.runner("plan_of_next_year")
        let claude = ClaudeRunner(path: "/c", baseEnvironment: Self.shell, runner: runner)
        await claude.checkAccount()
        #expect(claude.payer == .unknown(leavesKeyOut: true))
        #expect(await claude.run(Self.start).succeeded)
        #expect(runner.commands.last?.environment?["ANTHROPIC_API_KEY"] == nil)
    }

    // A sign-in with a plan counts from the next run, with nothing else asking first: a run that
    // would get the key asks again just before it starts.
    @Test(arguments: [["--bg", "go"], ["-p", "go"]])
    func aNewPlanCountsFromTheNextRun(arguments: [String]) async {
        let method = Mutex<String?>("none")
        let runner = Self.runner { method.withLock { $0 } }
        let claude = ClaudeRunner(path: "/c", baseEnvironment: Self.shell, runner: runner)
        await claude.checkAccount()
        _ = await claude.run(arguments)
        #expect(runner.commands.last?.environment?["ANTHROPIC_API_KEY"] == "sk-test")
        method.withLock { $0 = "claude.ai" }
        _ = await claude.run(arguments)
        #expect(runner.commands.last?.arguments == arguments)
        #expect(runner.commands.last?.environment?["ANTHROPIC_API_KEY"] == nil)
    }

    // Only a run that would be billed to the key costs a check. With a plan, no key or a gateway
    // there's none, and neither the session list nor a stop asks, as no model runs.
    @Test func onlyARunOnTheKeyChecksFirst() async {
        let gateway = Self.shell.merging(["ANTHROPIC_BASE_URL": "https://g.example.com"]) { $1 }
        let cases: [(env: [String: String], method: String, arguments: [String])] = [
            (Self.shell, "claude.ai", Self.start), (["PATH": "/login"], "none", Self.start),
            (gateway, "none", Self.start), (Self.shell, "none", ["agents", "--json"]),
            (Self.shell, "none", ["stop", "0000aaaa"]),
        ]
        for (env, method, arguments) in cases {
            let runner = Self.runner(method)
            let claude = ClaudeRunner(path: "/c", baseEnvironment: env, runner: runner)
            await claude.checkAccount()
            for _ in 1...3 { #expect(await claude.run(arguments).succeeded) }
            #expect(runner.commands.filter { $0.arguments == Self.check }.count == 1)
            #expect(runner.commands.count == 4)
        }
    }

    // Runs that start together share one check.
    @Test func runsThatStartTogetherShareOneCheck() async {
        let runner = Self.runner("none")
        let claude = ClaudeRunner(path: "/c", baseEnvironment: Self.shell, runner: runner)
        await claude.checkAccount()
        runner.hold()
        let runs = (1...3).map { n in Task { await claude.run(["--bg", "go \(n)"]) } }
        await runner.held.wait(for: "the shared check")
        // The others get to the same check before it ends.
        for _ in 1...50 { await Task.yield() }
        runner.release()
        for run in runs { #expect(await run.value.succeeded) }
        #expect(runner.commands.filter { $0.arguments == Self.check }.count == 2)
        #expect(runner.commands.suffix(3).allSatisfy { $0.arguments.first == "--bg" })
    }

    // A plan's long-lived token is the user's own, so it goes to the runs, and the plan it belongs
    // to pays instead of the key.
    @Test func aPlansTokenInTheShellPays() async {
        let env = Self.shell.merging(["CLAUDE_CODE_OAUTH_TOKEN": "t"]) { $1 }
        let runner = Self.runner("oauth_token")
        let claude = ClaudeRunner(path: "/c", baseEnvironment: env, runner: runner)
        await claude.checkAccount()
        _ = await claude.run(Self.start)
        #expect(runner.commands.count == 2)
        #expect(runner.commands.allSatisfy { $0.environment?["CLAUDE_CODE_OAUTH_TOKEN"] == "t" })
        #expect(runner.commands.allSatisfy { $0.environment?["ANTHROPIC_API_KEY"] == nil })
        #expect(claude.payer == .plan(leavesKeyOut: true))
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

    // However the address of the API itself is written, and with a value that's no address, it's no
    // gateway, so a plan still keeps the key out.
    @Test(arguments: [
        "https://API.Anthropic.com", "https://api.anthropic.com.", " https://api.anthropic.com ",
        "api.anthropic.com", " ",
    ])
    func theAPIsOwnAddressIsNoGateway(address: String) async {
        let env = Self.shell.merging(["ANTHROPIC_BASE_URL": address]) { $1 }
        let runner = Self.runner("claude.ai")
        let claude = ClaudeRunner(path: "/c", baseEnvironment: env, runner: runner)
        await claude.checkAccount()
        #expect(claude.environment["ANTHROPIC_API_KEY"] == nil)
        #expect(claude.payer == .plan(leavesKeyOut: true))
    }

    @Test func aBlankTokenForTheAPIIsNoSetUp() async {
        let env = Self.shell.merging(["ANTHROPIC_AUTH_TOKEN": " "]) { $1 }
        let runner = Self.runner("claude.ai")
        let claude = ClaudeRunner(path: "/c", baseEnvironment: env, runner: runner)
        await claude.checkAccount()
        #expect(claude.environment["ANTHROPIC_API_KEY"] == nil)
        #expect(claude.payer == .plan(leavesKeyOut: true))
    }

    // A cloud provider the user set in their shell reaches the runs and comes before the key, so
    // the key stays out, no run waits for a check, and one that fails stops nothing.
    @Test(arguments: [
        "CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_MANTLE", "CLAUDE_CODE_USE_VERTEX",
        "CLAUDE_CODE_USE_FOUNDRY", "CLAUDE_CODE_USE_ANTHROPIC_AWS",
        "CLAUDE_CODE_USE_ANTHROPIC_GOOGLE_CLOUD",
    ])
    func aProviderInTheShellPays(name: String) async {
        let env = Self.shell.merging([name: "1"]) { $1 }
        let runner = Self.runner(nil)
        let claude = ClaudeRunner(path: "/c", baseEnvironment: env, runner: runner)
        #expect(claude.payer == .other)
        #expect(await claude.run(Self.start).succeeded)
        #expect(runner.commands.map(\.arguments) == [Self.start])
        #expect(runner.commands.last?.environment?[name] == "1")
        #expect(runner.commands.last?.environment?["ANTHROPIC_API_KEY"] == nil)
    }

    // A provider that's switched off doesn't pay, so the usual rule holds.
    @Test func aProviderThatIsOffChangesNothing() async {
        let env = Self.shell.merging(["CLAUDE_CODE_USE_BEDROCK": "0"]) { $1 }
        let claude = ClaudeRunner(path: "/c", baseEnvironment: env, runner: Self.runner("none"))
        await claude.checkAccount()
        #expect(claude.payer == .shellKey)
        #expect(claude.environment["ANTHROPIC_API_KEY"] == "sk-test")
    }

    // Each sign-in, with who pays when the shell has no key and when it has one.
    private static let signIns: [(method: String?, plain: AccountPayer, keyed: AccountPayer)] = [
        ("claude.ai", .plan(leavesKeyOut: false), .plan(leavesKeyOut: true)),
        ("none", .nobody, .shellKey), ("api_key_helper", .other, .shellKey),
        ("oauth_token", .plan(leavesKeyOut: false), .plan(leavesKeyOut: true)),
        ("third_party", .other, .other),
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
    }

    // A token the user set for the API comes before the key, so the set-up stays whole whatever
    // the check says, and no run waits for one.
    @Test(arguments: ["oauth_token", nil])
    func aTokenForTheAPIKeepsTheWholeSetUp(method: String?) async {
        let env = Self.shell.merging(["ANTHROPIC_AUTH_TOKEN": "t"]) { $1 }
        let runner = Self.runner(method)
        let claude = ClaudeRunner(path: "/c", baseEnvironment: env, runner: runner)
        await claude.checkAccount()
        #expect(claude.payer == .other)
        #expect(await claude.run(Self.start).succeeded)
        #expect(runner.commands.count == 2)
        #expect(runner.commands.last?.environment?["ANTHROPIC_API_KEY"] == "sk-test")
        #expect(runner.commands.last?.environment?["ANTHROPIC_AUTH_TOKEN"] == "t")
    }
}
