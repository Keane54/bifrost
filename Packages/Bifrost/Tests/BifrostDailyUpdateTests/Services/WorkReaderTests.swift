import BifrostFoundation
import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import BifrostDailyUpdate

// The read of a day from the picked repositories, GitHub and the board
// (docs/behaviour/daily-update.md, "Repositories"). git is real and its repositories are
// throwaway. gh is a fake, and claude is the fake one.
@MainActor
@Suite("the read of the work", .testTimeLimit, .tags(.realProcess))
struct WorkReaderTests {
    private func reader(
        _ home: RunHome, runner: any CommandRunner = ProcessRunner()
    ) -> WorkReader {
        let gh = GHCommand(
            path: "gh", environment: [:], folder: home.layout.runsFolder, runner: home.gh)
        return WorkReader(
            claude: home.claude,
            git: WorkGit(
                path: testGit, environment: ThrowawayRepo.environment, skipRoots: SkipRoots([]),
                runner: runner),
            hub: WorkHub(gh: gh), layout: home.layout, skills: home.skills,
            report: home.record, calendar: calendar())
    }

    private func read(
        _ home: RunHome, _ settings: DailySettings, state: DailyState = .empty,
        runner: any CommandRunner = ProcessRunner()
    ) async throws(RunFailure) -> WorkReading {
        let folder: URL
        do {
            folder = try await RunFolders.prepare(
                in: home.layout.runsFolder, of: home.layout, at: wednesday(9, 30), keep: 10)
        } catch {
            throw .claudeFailed(error.message)
        }
        return try await reader(home, runner: runner).read(
            settings, state: state, now: wednesday(9, 30), folder: folder)
    }

    // Two repositories side by side, and only one is picked. Nothing that starts names the other,
    // and neither does anything that comes out.
    @Test func aRepoThatIsNotPickedIsNeverRead() async throws {
        let home = try RunHome(ghResult: ExecResult(.exited(1), stderr: "HTTP 502"))
        defer { home.finish() }
        let shop = try ThrowawayRepo("shop", in: home.folder)
        try shop.git("remote", "add", "origin", "https://github.com/example/shop.git")
        try shop.commit("Hold the basket", at: day(1, 12))
        let ferns = try ThrowawayRepo("fern-diary", in: home.folder)
        try ferns.git("remote", "add", "origin", "https://github.com/me/fern-diary.git")
        try ferns.commit("Water the ferns", at: day(1, 20))
        var settings = settings()
        settings.repos = [DailyRepo(path: shop.path)]
        let runner = CountingRunner()
        let reading = try await read(home, settings, runner: runner)
        expectEqual(reading.pieces.map(\.commits), [["Hold the basket"]])
        #expect(!runner.commands.isEmpty)
        #expect(runner.commands.allSatisfy { !$0.arguments.joined().contains("fern") })
        let asked = home.gh.commands.compactMap(\.input).map { String(decoding: $0, as: UTF8.self) }
        #expect(asked.count == 1 && asked[0].contains("repo:example"))
        #expect(!asked[0].contains("fern"))
        #expect(!String(describing: reading).contains("ferns"))
        // GitHub didn't answer, so the draft goes on with what this Mac knows and says so.
        expectEqual(reading.notices, [DailyNotice(.pullRequestsMissing)])
        #expect(reading.pieces.first?.facts.merged.state != .yes)
        expectEqual(home.events, [.reposRead, .pullRequestsMissing(.failed("HTTP 502"))])
    }

    // A repository that the login can't see is left out by GitHub without an error, so the draft
    // has to say it.
    @Test func aRepoThatGitHubLeavesOutIsNamed() async throws {
        let answer = """
            {"data":{"viewer":{"login":"me"},"mine":{"issueCount":0,"nodes":[]},
            "given":{"issueCount":0,"nodes":[]},"r0":null}}
            """
        let home = try RunHome(ghResult: ExecResult(.exited(0), stdout: answer))
        defer { home.finish() }
        let shop = try ThrowawayRepo("shop", in: home.folder)
        try shop.git("remote", "add", "origin", "https://github.com/example/shop.git")
        try shop.commit("Hold the basket", at: day(1, 12))
        var settings = settings()
        settings.repos = [DailyRepo(path: shop.path)]
        let reading = try await read(home, settings)
        expectEqual(reading.notices, [DailyNotice(.pullRequestsMissing, detail: "example/shop")])
        expectEqual(reading.notices.first?.text.contains("example/shop"), true)
    }

    // With merged PRs off, GitHub isn't asked. An area that's off keeps its repositories closed.
    @Test func whatIsOffIsNotAsked() async throws {
        let home = try RunHome()
        defer { home.finish() }
        let shop = try ThrowawayRepo("shop", in: home.folder)
        try shop.git("remote", "add", "origin", "https://github.com/example/shop.git")
        try shop.commit("Hold the basket", at: day(1, 12))
        var settings = settings(areas: [areaOne, WorkArea(id: "off", on: false, name: "Off")])
        settings.mergedPrs = false
        settings.repos = [
            DailyRepo(path: shop.path), DailyRepo(path: "/nonexistent-bifrost-test", area: "off"),
        ]
        let reading = try await read(home, settings)
        #expect(reading.pieces.count == 1 && reading.notices.isEmpty)
        #expect(home.gh.commands.isEmpty)
    }

    @Test func theBoardSaysWhyInARunOfItsOwn() async throws {
        let home = try RunHome()
        defer { home.finish() }
        let shop = try ThrowawayRepo("shop", in: home.folder)
        try shop.git("checkout", "-q", "-b", "shop-7-basket")
        try shop.commit("Hold the basket", at: day(1, 12))
        let json = """
            {"version":1,"tickets":[{"id":"SHOP-7","title":"Pay again","mine":true,\
            "why":"People start again","criteria":{"done":1,"total":2,"left":["Try twice"]}}]}
            """
        try home.write(
            "fake-daily-result.json",
            reply("\(BoardResult.begin)\n\(json)\n\(BoardResult.end)"))
        var settings = boardSettings()
        settings.repos = [DailyRepo(path: shop.path)]
        let reading = try await read(home, settings)
        let piece = try #require(reading.pieces.first)
        #expect(piece.what == "Pay again" && piece.why == "People start again")
        #expect(piece.facts.confirmed.state == .no && reading.tickets == ["SHOP-7"])
        // The same locked run as before: the user's read tools and no others.
        let call = try #require(home.runCalls.first)
        #expect(call.contains("bifrost-board=") && call.contains("--permission-mode dontAsk"))
        #expect(!call.contains("mcp__board__update_item Skill"))
        // It's told which tickets to read, and nothing about the commits.
        let folder = try #require(home.runFolders.first)
        let input = try String(
            contentsOf: home.layout.runsFolder.appending(path: "\(folder)/input.json"),
            encoding: .utf8)
        #expect(input.contains("SHOP-7") && !input.contains("basket"))
    }

    // One of the chosen connections is off, so nothing reads the board, not even with the other
    // one. The draft still comes from the repository and says which one it was.
    @Test func aConnectionThatIsOffStopsTheReadOfTheBoard() async throws {
        let home = try RunHome()
        defer { home.finish() }
        let shop = try ThrowawayRepo("shop", in: home.folder)
        try shop.commit("Hold the basket", at: day(1, 12))
        try home.write("fake-daily-result.json", reply("I looked at the board."))
        try home.write("fake-mcp-list.txt", listing)
        var settings = boardSettings()
        settings.repos = [DailyRepo(path: shop.path)]
        let docs = "claude.ai Claude Docs"
        settings.jobConnections = [
            .dailyUpdate: [JobConnection(name: docs, place: try listedPlace(docs))]
        ]
        let reading = try await read(home, settings)
        expectEqual(reading.pieces.count, 1)
        expectEqual(
            reading.notices, [DailyNotice(.boardMissing, detail: docs, status: "needs-auth")])
        #expect(home.runCalls.isEmpty)
        // With one that works, the agent gets both, and is told which one the board is.
        let slack = "plugin:slack:slack"
        settings.jobConnections = [
            .dailyUpdate: [JobConnection(name: slack, place: try listedPlace(slack))]
        ]
        _ = try await read(home, settings)
        #expect(home.runCalls.count == 1)
        let folder = try #require(home.runFolders.last)
        let file = home.layout.runsFolder.appending(path: "\(folder)/input.json")
        let input = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: file))
        expectEqual(input.object?["source"]?.object?["server"], "board")
        expectEqual(
            input.object?["background"],
            [["server": "plugin:slack:slack", "tools": [.string(slackTools[0])]]])
    }

    // Any trouble with the board costs its facts and not the draft.
    @Test func aBoardThatFailsIsLeftOut() async throws {
        let home = try RunHome()
        defer { home.finish() }
        let shop = try ThrowawayRepo("shop", in: home.folder)
        try shop.commit("Hold the basket", at: day(1, 12))
        try home.write("fake-daily-result.json", reply("I looked at the board."))
        var settings = boardSettings()
        settings.repos = [DailyRepo(path: shop.path)]
        let reading = try await read(home, settings)
        expectEqual(reading.pieces.count, 1)
        expectEqual(reading.notices, [DailyNotice(.boardMissing)])
        expectEqual(home.events, [.reposRead, .boardMissing(.badResult)])
    }

    // A repository that's gone is said once. With all of them gone, an empty day would be a lie.
    @Test func aRepositoryThatIsGone() async throws {
        let home = try RunHome()
        defer { home.finish() }
        let shop = try ThrowawayRepo("shop", in: home.folder)
        try shop.commit("Hold the basket", at: day(1, 12))
        var settings = settings()
        let gone = DailyRepo(path: "/nonexistent-bifrost-test/old-shop")
        settings.repos = [gone, DailyRepo(path: shop.path)]
        let reading = try await read(home, settings)
        expectEqual(reading.notices, [DailyNotice(.repoMissing, detail: "old-shop")])
        #expect(reading.pieces.count == 1 && home.events == [.repoMissing("old-shop")])
        settings.repos = [gone]
        await #expect(throws: RunFailure.reposMissing) { try await read(home, settings) }
    }

    // Two worktrees of one repository, both picked, are read once.
    @Test func aRepositoryPickedTwiceIsReadOnce() async throws {
        let home = try RunHome()
        defer { home.finish() }
        let shop = try ThrowawayRepo("shop", in: home.folder)
        try shop.commit("Hold the basket", at: day(1, 12))
        let tree = shop.path + "-tree"
        try shop.git("worktree", "add", "-q", "-b", "other", tree)
        var settings = settings()
        settings.repos = [DailyRepo(path: shop.path), DailyRepo(path: tree)]
        try await expectEqual(read(home, settings).pieces.count, 1)
    }
}

// The real runner, with each command kept.
private final class CountingRunner: CommandRunner {
    private let kept = Mutex<[Command]>([])
    var commands: [Command] { kept.withLock { $0 } }

    func run(_ command: Command) async -> ExecResult {
        kept.withLock { $0.append(command) }
        return await ProcessRunner().run(command)
    }
}
