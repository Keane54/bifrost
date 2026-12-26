// What a conflict round needs on top of a CIWorld (CIWorld.swift), for ConflictRoundCutTests and
// ConflictRoundJourneyTests. The branch feat and its target main each change line eleven of
// src/app.ts, the agent is a few lines that settle it in the copy and write the result, and each
// story begins as a copy of a folder that an earlier part of it left on disk (Seed).
import BifrostFoundation
import BifrostReviewsTestSupport
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

// What the agent does with the conflict in its turn.
enum Settles {
    // Line eleven becomes this text.
    case line(String)
    // It says that it's done, with the markers still there.
    case nothing
    case asks(String)

    static let both = Settles.line("both")
}

extension Hub {
    static let conflicting = Hub(mergeable: "CONFLICTING")
    // The checks of a merge that just got there.
    static let merged = Hub(jobs: Hub.running.jobs)
}

extension CIWorld {
    // GitHub says that PR 7 conflicts until the branch moves. pushes: Bifrost may push a merge by
    // itself. turn: the agent has done its turn just before Bifrost starts.
    static func conflicting(
        _ seed: Seed, _ turn: Settles? = nil, hub: Hub = .conflicting, later: Hub = .merged,
        broken: String? = nil, pushes: Bool = true, coAuthor: Bool = false,
        plan: Steps.Plan? = nil, _ before: (CIWorld) async throws -> Void = { _ in }
    ) async throws -> CIWorld {
        try await CIWorld(
            seed, hub: hub, later: later, broken: broken, fixesCI: false, coAuthor: coAuthor,
            plan: plan
        ) { w in
            w.resolves(true, pushes: pushes)
            try w.branchSays()
            if let turn { try w.settles(turn) }
            try await before(w)
        }
    }

    // The settings for conflicts.
    func resolves(_ on: Bool, pushes: Bool) {
        (config.resolveConflicts, config.pushMerges) = (on, pushes)
        rounds.apply(config)
    }

    // What GitHub says of the branch right before a merge goes by itself: nothing against it.
    func branchSays(approvers: [String] = []) throws {
        let branch = FakeBranch(
            fields: [
                "headRefOid": head.hex, "mergeable": "CONFLICTING", "mergeStateStatus": "DIRTY",
                "headRef": ["refUpdateRule": NSNull()],
            ], approvers: approvers)
        github.answers[BranchQueries.mergingName] = .success(try branch.answer())
    }

    // MARK: - The agent

    // The edit of the turn and its result file, with the commits and the token of its round.
    func settles(_ turn: Settles) throws {
        let round = try #require(prState.round)
        var result: [String: JSONValue] = [
            "version": 1, "pr": .string(pr.text), "round": .string(try #require(round.token)),
            "headSha": .string(try #require(round.headSHA).hex),
            "baseSha": .string(try #require(round.baseSHA).hex),
        ]
        switch turn {
        case .asks(let reason):
            result.merge(["outcome": "needs-you", "reason": .string(reason)]) { $1 }
        case .line(let text):
            try write(Self.lines(text), to: Self.app)
            fallthrough
        case .nothing: result.merge(["outcome": "resolved", "files": [.string(Self.app)]]) { $1 }
        }
        try ReviewData.json(.object(result)).write(to: try #require(files).result)
    }

    func round(_ turn: Settles, typed sends: Int = 0) async throws {
        let round = try await roundRuns(typed: sends)
        try settles(turn)
        await show(.idle)
        await ended(round)
    }

    // You ask the agent for a change of your own, on the commit that the copy is at.
    func asksOwnRequest(on commit: CommitID) throws {
        try Self.ownRequest(pr, on: commit).write(to: ownRequestFile)
    }
    var ownRequestFile: URL {
        Self.layout(root).inputFolder(pr.repo, number: 7).appending(path: OwnRequestFile.name)
    }
    nonisolated static func ownRequest(_ pr: PRKey, on commit: CommitID) -> Data {
        ReviewData.json([
            "version": 1, "pr": .string(pr.text), "headSha": .string(commit.hex),
            "commit": ["message": "refactor: rename it", "paths": [.string(app)]],
        ])
    }

    // MARK: - What the user does and sees

    var conflict: ConflictMark? { prState.conflict }
    // The finished merge that waits for a click.
    var kept: KeptMerge? { conflict?.kept }
    var row: ReviewRow? { Rows.mine(poll, store.state).first }

    // Resolve now, up to where the agent works again in the session that's there.
    func resolveNowRuns() async throws -> Task<Void, Never> {
        await rest()
        await rounds.resolveNow(pr)
        return try await roundRuns(typed: 1)
    }

    // What the next poll starts by itself, or nil when that's nothing.
    func nextPollStarts() async -> String? {
        await rest()
        return await starts()
    }

    // Push merge, and the round that it starts.
    func push(_ merge: CommitID) async {
        await rest()
        await rounds.pushMerge(pr, merge, click: UserClick())
        await rest()
    }

    // All that the next start finds, once Bifrost has quit: each file and ref, what git has added,
    // and how often something went out. Loose objects, git's logs and half a save don't count, as
    // nothing reads them. The commits that a round makes have the time in them, and the session's
    // profile the folder, so they go by the order they come in.
    func leftOnDisk() async -> [String: String] {
        let seeded = [commits.head, commits.base, commits.person, prState.round?.startSHA]
        var names = Dictionary(
            uniqueKeysWithValues: Set(seeded.compactMap { $0?.hex }).map { ($0, $0) })
        func plain(_ text: String) -> String {
            text.replacing(root, with: "").replacing(/[0-9a-f]{40,64}/) { match in
                let id = String(match.output)
                let name = names[id] ?? "made \(names.count)"
                names[id] = name
                return name
            }
        }
        var left = [
            "added": await ask(["ls-files", "--stage"], in: .copy), "pushes": "\(pushes)",
        ]
        let skipped = ["/objects/", "/logs/", "/hooks/", "/index", ".tmp"]
        for path in FileManager.default.subpaths(atPath: root)?.sorted() ?? []
        where !skipped.contains(where: ("/" + path).contains) {
            guard let data = FileManager.default.contents(atPath: root + "/" + path) else {
                continue
            }
            left[plain(path)] = plain(String(decoding: data, as: UTF8.self))
        }
        return left
    }

    func copyIsAt() async -> CommitID? {
        CommitID(await ask(["rev-parse", "HEAD"], in: .copy))
    }
    // The clone keeps these finished commits.
    func refs() async -> [CommitID] {
        await ask(["for-each-ref", "--format=%(objectname)", "refs/bifrost/held"], in: .clone)
            .split(separator: "\n").compactMap { CommitID(String($0)) }
    }
    func text(of commit: CommitID, in place: Place = .hub) async -> String {
        await ask(["show", "\(commit.hex):\(Self.app)"], in: place) + "\n"
    }
}

// MARK: - The places that a story starts from

extension Seed {
    // PR 7 conflicts with main, and Bifrost has done nothing yet. union: the branch lets git keep
    // the lines of both sides (merge=union).
    @MainActor static func conflict(union: Bool = false) async throws -> Seed {
        try await shared("conflict \(union)") {
            let f = try RepoFixture()
            defer { f.folder.remove() }
            let repo = try #require(RepoName("Owner-A/Repo-A"))
            let work = f.root + "/work/" + repo.key, bare = f.root + "/sources/" + repo.key + ".git"
            var files = [CIWorld.app: CIWorld.lines("")]
            if union { files[".gitattributes"] = "*.ts merge=union\n" }
            let root = try await f.source(repo, files: files)
            func commit(_ text: String, on parent: CommitID, to refs: [String]) async throws
                -> CommitID
            {
                try await f.setup(["reset", "-q", "--hard", parent.hex], in: work)
                try text.write(
                    toFile: work + "/" + CIWorld.app, atomically: false, encoding: .utf8)
                try await f.setup(["commit", "-q", "-am", "change"], in: work)
                try await f.setup(["push", "-q", bare] + refs.map { "HEAD:\($0)" }, in: work)
                return try #require(CommitID(await f.gitOutput(["rev-parse", "HEAD"], in: work)))
            }
            let head = try await commit(
                CIWorld.lines("feat"), on: root, to: ["refs/pull/7/head", "refs/heads/feat"])
            let person = try await commit(
                CIWorld.lines("feat").replacing("line 2\n", with: "line two\n"), on: head,
                to: ["refs/made/person"])
            let base = try await commit(CIWorld.lines("main"), on: root, to: ["refs/heads/main"])
            try FileManager.default.removeItem(atPath: work)
            let clone = String(f.clone(repo).dropLast())
            try "{\"projects\": {\"\(clone)\": {\"hasTrustDialogAccepted\": true}}}".write(
                toFile: f.root + "/.claude.json", atomically: false, encoding: .utf8)
            let mode = f.root + "/skills/" + ConflictRound.modeFile
            try FileManager.default.createDirectory(
                atPath: (mode as NSString).deletingLastPathComponent,
                withIntermediateDirectories: true)
            try "The conflict mode.\n".write(toFile: mode, atomically: false, encoding: .utf8)
            let store = try await ReviewsStore.open(
                layout: f.layout, log: Recorder<StoreEvent>(), steps: .unflushed)
            let pr = try #require(PRKey(text: "Owner-A/Repo-A#7"))
            await store.update { state in
                state.turnedOnAt = Rows.at(-2 * 24 * 60)
                state.fixFrom = Rows.at(-24 * 60)
                state.consentToConflictFix()
                state.consentToMergePush()
                // An earlier CI round on this head, so a merge has a chain to join.
                state.prs[pr, default: PRState()].ci = CIMark(chain: [head])
            }
            await ended(store.close())
            return try Seed(
                root: f.root,
                commits: Commits(head: head, base: base, signed: head, person: person))
        }
    }

    // The agent works in its first turn, and has changed nothing yet.
    @MainActor static func resolving() async throws -> Seed {
        try await shared("resolving") {
            let w = try await CIWorld.conflicting(try await conflict())
            _ = try await w.roundRuns()
            let seed = try Seed(
                root: w.root, commits: w.commits, token: try #require(w.prState.round?.token),
                agent: w.sessionStart)
            await w.end()
            return seed
        }
    }

    // What a turn left once its round had ended, or where Bifrost quit in the push of its merge.
    @MainActor private static func after(
        _ name: String, _ turn: Settles, pushes: Bool = true, quit cut: Steps.Cut? = nil
    ) async throws -> Seed {
        try await shared(name) {
            let w = try await CIWorld.conflicting(
                try await resolving(), turn, pushes: pushes,
                plan: cut.map { Steps.Plan(step: .first("git push"), cut: $0) })
            await w.rest()
            expectEqual(w.steps.isDead, (cut != nil))
            await w.quit()
            let seed = try Seed(root: w.root, commits: w.commits, agent: w.sessionStart)
            await w.end()
            return seed
        }
    }

    // A finished merge waits for its click.
    @MainActor static func merged() async throws -> Seed {
        try await after("merged", .both, pushes: false)
    }
    // The agent couldn't resolve it and said why.
    @MainActor static func unresolved() async throws -> Seed {
        try await after("unresolved", .asks("Only you can pick the line."))
    }
    // Bifrost quit in the push of a merge, before it got to GitHub or after.
    @MainActor static func pushing(landed: Bool) async throws -> Seed {
        try await after("pushing \(landed)", .both, quit: landed ? .quitAfter : .quit)
    }
}
