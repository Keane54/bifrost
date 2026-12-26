// The rounds of the review comments in the world of CIWorld: PR 7 of the user has conversations,
// the agent answers them, and GitHub keeps what Bifrost writes there (RequestJourneyTests,
// OwnWorkJourneyTests, AwayJourneyTests, RequestCutTests).
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

// What the agent does in its turn: the files it leaves in the copy, or nil for one that goes, and
// its result.
struct AgentTurn {
    var files: [String: String?] = [:]
    var items: [JSONValue]
    // The paths of its fix.
    var fix: [String]?
    var message = CIWorld.message
    var checks = "passed"
    // Anything else in the result, over what's there.
    var extra: [String: JSONValue] = [:]

    static let workflow = ".github/workflows/ci.yml"

    static func fixed(_ id: String, by commit: CommitID? = nil) -> JSONValue {
        var item: [String: JSONValue] = ["id": .string(id), "outcome": "fixed"]
        if let commit { item["by"] = .string(commit.hex) }
        return .object(item)
    }
    static func reply(_ id: String, _ text: String = "It's fine as it is.") -> JSONValue {
        ["id": .string(id), "outcome": "no-fix", "reply": .string(text)]
    }
    static func nothing(_ id: String) -> JSONValue {
        ["id": .string(id), "outcome": "no-action"]
    }
    static func asks(_ id: String, _ text: String = "Shall I read the other folder?") -> JSONValue {
        ["id": .string(id), "outcome": "needs-you", "question": .string(text)]
    }
    static func proposes(_ id: String, _ kind: String, _ value: JSONValue) -> JSONValue {
        [
            "id": .string(id), "outcome": "needs-you", "summary": "It wants the jobs read-only.",
            "proposal": "They never write.", kind: value,
        ]
    }
    static func holds(_ id: String, _ paths: [String]) -> JSONValue {
        proposes(
            id, "change",
            ["message": "ci: read-only", "paths": .array(paths.map(JSONValue.string))])
    }

    // It fixes the test for the first conversation, and answers the second.
    static let fixes = AgentTurn(
        files: [CIWorld.test: CIWorld.lines("fixed")], items: [fixed("PRRT_1"), reply("PRRT_2")],
        fix: [CIWorld.test])
    // A change of a workflow waits for you, and the second conversation gets its answer.
    static let holds = AgentTurn(
        files: [workflow: "permissions: read-all\n"],
        items: [holds("PRRT_1", [workflow]), reply("PRRT_2")])
}

extension AgentTurn {
    // The same turn for a round that has only some of the conversations. One that has its answer
    // already needs nothing.
    func only(_ items: Set<String>, answered: (String) -> Bool) -> AgentTurn {
        var turn = self
        turn.items = self.items.compactMap { item in
            guard let id = item.object?["id"]?.string, items.contains(id) else { return nil }
            return answered(id) ? Self.nothing(id) : item
        }
        let outcomes = turn.items.compactMap { $0.object?["outcome"]?.string }
        if !outcomes.contains("fixed") { turn.fix = nil }
        if !outcomes.contains(where: ["fixed", "needs-you"].contains) { turn.files = [:] }
        return turn
    }
}

extension WritesData.Thread {
    // As the poll lists it.
    var polled: PRThread {
        PRThread(
            id: NodeID(id)!, resolved: resolved, path: CIWorld.test, line: 12, reviewID: nil,
            comments: comments.map {
                PRComment(
                    id: NodeID($0.id)!, databaseID: 1, author: Rows.person($0.login), body: $0.body,
                    createdAt: $0.at, url: nil)
            })
    }
}

extension CIWorld {
    static let settings = ReviewsConfig(autoFix: true)
    static let two = [WritesData.thread("PRRT_1"), WritesData.thread("PRRT_2")]

    // turn: the agent has done its turn just before Bifrost starts, and the round goes on from it.
    static func asked(
        _ seed: Seed, _ turn: AgentTurn? = nil, threads: [WritesData.Thread] = CIWorld.two,
        hub: Hub = .passed, config: ReviewsConfig = CIWorld.settings, plan: Steps.Plan? = nil,
        _ before: (CIWorld) async throws -> Void = { _ in }
    ) async throws -> CIWorld {
        try await CIWorld(seed, hub: hub, later: hub, config: config, plan: plan) { w in
            w.threads = threads
            if let turn { try w.does(turn, resultToo: true) }
            try await before(w)
        }
    }

    // The files of the turn, and its result.
    func does(_ turn: AgentTurn, resultToo: Bool = true) throws {
        for (path, text) in turn.files { try save(text, at: path) }
        guard resultToo else { return }
        try ReviewData.json(result(turn)).write(to: try #require(files).result)
    }

    // The items in the input of the round.
    func items() throws -> [[String: JSONValue]] {
        try input()["items"]?.array?.compactMap(\.object) ?? []
    }

    func result(_ turn: AgentTurn) throws -> JSONValue {
        let round = try #require(prState.round)
        var result: [String: JSONValue] = [
            "version": 1, "pr": .string(pr.text),
            "headSha": .string(try #require(round.headSHA).hex),
            "round": .string(try #require(round.token)), "items": .array(turn.items),
            "commit": .null, "checks": .string(turn.checks),
        ]
        if let paths = turn.fix {
            result["commit"] = [
                "message": .string(turn.message), "paths": .array(paths.map(JSONValue.string)),
            ]
        }
        return .object(result.merging(turn.extra) { $1 })
    }

    // A file in the copy, with its folders, or nil for one that goes.
    func save(_ text: String?, at path: String) throws {
        let file = URL(filePath: worktree + "/" + path)
        guard let text else { return try FileManager.default.removeItem(at: file) }
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: false, encoding: .utf8)
    }

    // The whole round: a poll or a click started it, the agent works, and it ends.
    func round(_ turn: AgentTurn, typed sends: Int = 0) async throws {
        let round = try await roundRuns(typed: sends)
        try does(turn)
        await show(.idle)
        await ended(round)
        await rest()
    }

    // The agent stops with no good result, and Bifrost waits a while before it believes that.
    func idles() async {
        let limit = deps.clock.nextDeadline?.offset
        await show(.idle)
        let due = deps.clock.now.offset + RoundEnd.settle
        await waitUntil { deps.clock.nextDeadline?.offset == due }
        deps.clock.advance(by: RoundEnd.settle)
        await waitUntil { deps.clock.nextDeadline?.offset == limit }
        await deps.poll()
    }
    // A result that Bifrost can't take gets one more try, in the same turn of the round.
    func tries(_ bad: AgentTurn) async throws {
        let limit = deps.clock.nextDeadline?.offset
        let sent = prompts.sends.count
        try does(bad)
        await idles()
        await waitUntil { prompts.sends.count == sent + 1 }
        await show(.busy)
        await waitUntil { deps.clock.nextDeadline?.offset == limit }
    }

    // Each way that a turn ends with nothing to send.
    func fails(_ how: String) async throws {
        let bad = AgentTurn(items: [AgentTurn.nothing("PRRT_1")])
        switch how {
        case "too long":
            deps.clock.advance(by: ReviewRounds.limit)
            await sessionParks()
        case "a prompt":
            await show(.waiting, waitingFor: "permission")
            await sessionParks()
        case "gone": await deps.sessionGoes(Self.session)
        case "no result": await idles()
        case "a bad result":
            try await tries(bad)
            try does(bad)
            await idles()
        default:
            let stop = Task { await rounds.stopSession(pr) }
            await sessionParks()
            await ended(stop)
        }
    }

    // Claude Code's own record of the session says that a command of this turn was refused.
    func wasRefused(_ text: String) throws {
        let folder = root + "/.claude/projects/a-project"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let lines: [JSONValue] = [
            [
                "type": "user",
                "message": ["content": .string("input-\(try #require(files).id).json")],
            ],
            [
                "type": "user",
                "message": ["content": [["type": "tool_result", "content": .string(text)]]],
            ],
        ]
        try lines.map { String(decoding: ReviewData.json($0), as: UTF8.self) + "\n" }.joined()
            .write(
                toFile: folder + "/\(Self.session).jsonl", atomically: false, encoding: .utf8)
    }

    // GitHub takes no push to the branch, as when it's protected, or takes them again.
    func refusePushes(_ on: Bool) throws {
        let hook = "\(root)/sources/\(pr.repo.key).git/hooks/pre-receive"
        guard on else { return try FileManager.default.removeItem(atPath: hook) }
        try FileManager.default.createDirectory(
            atPath: (hook as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try "#!/bin/sh\necho 'protected branch' >&2\nexit 1\n".write(
            toFile: hook, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook)
    }

    // A commit on the head of the PR that adds a submodule.
    func submodule() async throws -> CommitID {
        _ = await ask(["read-tree", head.hex])
        _ = await ask(["update-index", "--add", "--cacheinfo", "160000,\(head.hex),sub"])
        let tree = await ask(["write-tree"])
        return try #require(
            CommitID(
                await ask([
                    "-c", "user.name=a", "-c", "user.email=a@example.com", "commit-tree", "-p",
                    head.hex, "-m", "sub", tree,
                ])))
    }

    // You click Try again. What's left goes, and then the agent works on what's still held.
    func triesAgain(_ turn: AgentTurn) async throws {
        let before = turns
        await rounds.tryAgain(pr)
        try await goesOn(turn, from: before)
    }
    // Your click goes on, also one from before a start: what's left goes, and then the agent works
    // when there's something for it.
    func goesOn(_ turn: AgentTurn, from before: Int = 0) async throws {
        func isCut() -> Bool { steps.isDead || steps.isStopped }
        await until(#_sourceLocation) {
            turns > before || isCut() || (isAtRest && store.state.queue.isEmpty)
        }
        if turns > before, !isCut() {
            let round = try await roundRuns(typed: prompts.sends.count)
            let items = Set(prState.round?.items.keys.map(\.text) ?? [])
            try does(turn.only(items) { !replies($0).isEmpty })
            await show(.idle)
            await ended(round)
        }
        await rest()
    }

    // You write a request of your own in the session, and Bifrost sees the end of that turn.
    func asksForChange(
        _ files: [String: String?], paths: [String], message: String = "refactor: rename it",
        on head: CommitID? = nil, extra: [String: JSONValue] = [:]
    ) throws {
        for (path, text) in files { try save(text, at: path) }
        let fields: [String: JSONValue] = [
            "version": 1, "pr": .string(pr.text), "headSha": .string((head ?? self.head).hex),
            "commit": [
                "message": .string(message), "paths": .array(paths.map(JSONValue.string)),
            ],
        ]
        try ReviewData.json(.object(fields.merging(extra) { $1 })).write(
            to: URL(filePath: ownFile))
    }
    var ownFile: String {
        Self.layout(root).inputFolder(pr.repo, number: 7).plainPath + "/" + OwnRequestFile.name
    }

    // A turn of yours in the session, to the end of what Bifrost does after it.
    func yourTurn(_ work: () throws -> Void) async throws {
        await show(.busy)
        try work()
        await show(.idle)
        let row = try #require(deps.row(Self.session))
        await waitUntil { self.rounds.sessions.sawFree(row) }
        await rest()
    }

    // Time goes by, on the wall and on the clock of the rounds alike.
    func pass(_ span: Duration) async throws {
        wall.date = wall.date.addingTimeInterval(Double(span.components.seconds))
        try await clock.sleep(for: span)
    }

    // MARK: - What everybody sees

    // What's in a conversation from Bifrost, in every life of it.
    func replies(_ id: String) -> [String] {
        threads.first { $0.id == id }?.comments.filter { $0.login == Rows.viewer }.map(\.body) ?? []
    }
    func isResolved(_ id: String) -> Bool { threads.first { $0.id == id }?.resolved == true }

    // The writes that GitHub took, but for a push of git.
    var writes: [String] {
        github.calls.compactMap { if case .write(let made) = $0 { made.mutation } else { nil } }
    }

    // The fix of a round as it's told in the conversation. A signed one is GitHub's own commit.
    var fixedBy: String { "Fixed by \(branch.short)" }

    func question(_ id: String) -> Question? { NodeID(id).flatMap { prState.questions[$0] } }
    func change(_ id: String) -> HeldChange? {
        if case .change(let held)? = question(id)?.ask { held } else { nil }
    }
    var heldItems: [String] { prState.held.map(\.text) }
    var handled: Set<String> { Set(prState.handled.keys.map(\.text)) }

    func heldRefs() async -> [String] {
        await ask(["for-each-ref", "--format=%(refname)", HeldRef.prefix(7)], in: .clone)
            .split(separator: "\n").map(String.init)
    }
    // What git has to say about the copy.
    func changesInCopy() async -> String { await ask(["status", "--porcelain"], in: .copy) }

    func saved() async -> [SavedCopy] {
        await repos.saved.idle()
        return await repos.saved.list()
    }
}

// MARK: - The places that a story starts from

extension Seed {
    // PR 7 with nothing done yet, and Bifrost may answer its comments by itself.
    @MainActor static func commented() async throws -> Seed {
        try await shared("commented") {
            let w = try await CIWorld(try await fresh(), hub: .passed, fixesCI: false)
            for (path, text) in [
                (RequestRound.modeFile, "The mode.\n"),
                ("skills/bifrost-review/writing.md", "Rules.\n"),
            ] {
                let file = URL(filePath: w.root + "/skills/" + path)
                try FileManager.default.createDirectory(
                    at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try text.write(to: file, atomically: false, encoding: .utf8)
            }
            await w.store.update { $0.autoFixConsent = true }
            return try await end(w)
        }
    }

    // The agent works on the two conversations, or on three, and has changed nothing yet.
    @MainActor static func answering() async throws -> Seed {
        try await answering("answering", CIWorld.two)
    }
    @MainActor static func answeringThree() async throws -> Seed {
        try await answering("answering three", CIWorld.two + [WritesData.thread("PRRT_3")])
    }
    @MainActor private static func answering(
        _ name: String, _ threads: [WritesData.Thread]
    ) async throws -> Seed {
        try await shared(name) {
            let w = try await CIWorld.asked(try await commented(), threads: threads)
            _ = try await w.roundRuns()
            let seed = try Seed(
                root: w.root, commits: w.commits, token: try #require(w.prState.round?.token),
                agent: w.sessionStart)
            await w.end()
            return seed
        }
    }

    // What the turn left once its round had ended.
    @MainActor static func after(_ name: String, _ turn: AgentTurn) async throws -> Seed {
        try await shared("requests " + name) {
            let w = try await CIWorld.asked(try await answering(), turn)
            await w.rest()
            #expect(w.prState.round == nil)
            return try await end(w)
        }
    }
    // A round had nothing to do, so its session and its clean copy are there.
    @MainActor static func idle() async throws -> Seed {
        try await after(
            "idle", AgentTurn(items: [AgentTurn.nothing("PRRT_1"), AgentTurn.nothing("PRRT_2")]))
    }
    // A change of a workflow waits for you.
    @MainActor static func holding() async throws -> Seed { try await after("holding", .holds) }

    // The push of a fix never got its answer, so the rest of the round waits for Try again.
    @MainActor static func kept(landed: Bool) async throws -> Seed {
        try await shared("kept \(landed)") {
            let plan = Steps.Plan(step: .first("git push"), cut: .down(landed: landed))
            let w = try await CIWorld.asked(try await answering(), .fixes, plan: plan)
            await w.rest()
            #expect(w.prState.outbox != nil)
            return try await end(w)
        }
    }

    @MainActor private static func end(_ w: CIWorld) async throws -> Seed {
        await w.quit()
        let seed = try Seed(root: w.root, commits: w.commits, agent: w.sessionStart)
        await w.end()
        return seed
    }
}
