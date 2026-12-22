// Held changes in the clone, with the real git on the worktree of PR 7 of a local repository: each
// one a commit of only its paths on the head, kept under its own ref, rebuilt on a new head only
// when the patch comes out the same, and dropped without touching a ref that moved.
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import BifrostReviews

@MainActor
@Suite("held changes", .serialized, .testTimeLimit, .tags(.realProcess))
struct HeldChangesTests {
    private static let workflow = ".github/workflows/ci.yml"
    // Nine numbered lines, so a change of line 5 has three lines of context on each side.
    private static let lines = (1...9).map { "line \($0)\n" }.joined()
    private static let lineFive = lines.replacingOccurrences(of: "line 5\n", with: "line five\n")

    // Two plans out of three changes: each is a commit of only its paths whose parent is the
    // head, under its own ref, and the worktree keeps all three with the index at the head.
    @Test func eachPlanIsItsOwnCommitOnTheHead() async throws {
        let f = try await threeChanges()
        defer { f.remove() }
        let plans = try twoPlans()
        let made = try await snapshot(f, plans)
        for (plan, change) in zip(plans, made) {
            #expect(change.owner == plan.owner && change.base == f.head)
            #expect(change.message == plan.message && change.paths == plan.paths)
            #expect(try await changed(f, from: f.head, to: change.commit) == plan.paths)
            #expect(try await parent(f, change.commit) == f.head.hex)
            #expect(await HeldChanges(git: f.git).find(change.commit, pr: f.pr) == .here)
        }
        #expect(
            made.map(\.stat) == [
                DiffStat(files: 1, added: 1, removed: 0), DiffStat(files: 1, added: 1, removed: 1),
            ])
        #expect(try await refs(f) == made.map { held($0.commit) }.sorted())
        let status = try await f.output(
            ["status", "--porcelain", "--untracked-files=all"], in: f.repo.worktree)
        let listed = status.split(separator: "\n").compactMap { $0.split(separator: " ").last }
        #expect(listed.map(String.init).sorted() == [Self.workflow, "a.txt", "b.txt"])
        #expect(try await staged(f) == "")
        #expect(try await f.output(["rev-parse", "HEAD"], in: f.repo.worktree) == f.head.hex)
    }

    // A .claude path is refused before git adds anything, so no ref keeps it and the index stays
    // at the head.
    @Test func aHeldCommitNeverHoldsAClaudeFile() async throws {
        let f = try await PushTestRepo.make()
        defer { f.remove() }
        try f.repo.write("a.txt", "held\n", in: f.repo.worktree)
        try f.repo.write(".claude/settings.json", "{}\n", in: f.repo.worktree)
        let owner = try ReviewData.node("PRRT_1")
        let plan = HeldPlan(
            owner: owner, message: "fix: settings", paths: ["a.txt", ".claude/settings.json"])
        let made = await HeldChanges(git: f.git).snapshot([plan], head: f.head, pr: f.pr)
        #expect(made == [owner: .failure(.refused(.claudeFolder))])
        #expect(!f.runner.all.contains { $0.contains("add") && $0.contains("-A") })
        #expect(try await refs(f).isEmpty)
        #expect(try await staged(f) == "")
    }

    // The file grows over 1 MiB between the check and git add: the made commit is refused, no ref
    // keeps it, and the index still goes back to the head.
    @Test func aCommitThatBreaksTheRuleAfterTheAddKeepsNoRef() async throws {
        let worktree = Mutex<String?>(nil)
        let f = try await PushTestRepo.make { args in
            guard args.contains("add"), args.contains("-A"), let root = worktree.withLock({ $0 })
            else { return }
            let large = Data(repeating: 0x61, count: CommitFileRule.maxFileBytes + 1)
            try? large.write(to: URL(filePath: root + "/a.txt"))
        }
        defer { f.remove() }
        worktree.withLock { $0 = f.repo.worktree }
        try f.repo.write("a.txt", "held\n", in: f.repo.worktree)
        let owner = try ReviewData.node("PRRT_1")
        let plan = HeldPlan(owner: owner, message: "fix: a", paths: ["a.txt"])
        let made = await HeldChanges(git: f.git).snapshot([plan], head: f.head, pr: f.pr)
        #expect(made == [owner: .failure(.refused(.tooLarge))])
        #expect(try await refs(f).isEmpty)
        #expect(try await staged(f) == "")
    }

    // The round's own fix commit after the snapshot holds only its path, since the index went
    // back to the head after each held commit.
    @Test func theFixCommitAfterASnapshotHoldsOnlyItsPaths() async throws {
        let f = try await threeChanges()
        defer { f.remove() }
        _ = try await snapshot(f, try twoPlans())
        let fix = try await FixCommit.make(
            paths: ["a.txt"], message: "fix: a", head: f.head, pr: f.pr, git: f.git)
        #expect(try await changed(f, from: f.head, to: fix) == ["a.txt"])
    }

    // Someone else's commit changes only c.txt: the rebuild is the same change on that commit,
    // under its own ref, with the same stat and a patch that matches byte for byte.
    @Test func aRebuildOnAHeadThatLeftTheFilesAloneIsTheSame() async throws {
        let f = try await PushTestRepo.make(files: ["b.txt": Self.lines])
        defer { f.remove() }
        let held = try await heldLineFive(f)
        let moved = try await move(f, ["c.txt": "three\n"])
        let changes = HeldChanges(git: f.git)
        let rebuilt = try await changes.rebuild(held, onto: moved, pr: f.pr)
        guard case .same(let change) = rebuilt else {
            Issue.record("The rebuild gave \(rebuilt).")
            return
        }
        #expect(change.base == moved && change.stat == held.stat && change.owner == held.owner)
        #expect(change.message == held.message && change.paths == held.paths)
        #expect(try await parent(f, change.commit) == moved.hex)
        #expect(try await changed(f, from: moved, to: change.commit) == ["b.txt"])
        #expect(await changes.find(change.commit, pr: f.pr) == .here)
        guard case .text(let seen) = await changes.patch(held, pr: f.pr),
            case .text(let now) = await changes.patch(change, pr: f.pr)
        else {
            Issue.record("A patch is missing.")
            return
        }
        #expect(HeldPatch.same(seen, now))
    }

    // A trailing space on a context line of the held hunk merges cleanly, but the user never saw
    // that context, so the rebuild is out of date and keeps no ref.
    @Test func aRebuildWhoseContextChangedIsOutOfDate() async throws {
        let f = try await PushTestRepo.make(files: ["b.txt": Self.lines])
        defer { f.remove() }
        let held = try await heldLineFive(f)
        let context = Self.lines.replacingOccurrences(of: "line 2\n", with: "line 2 \n")
        let moved = try await move(f, ["b.txt": context])
        let rebuilt = try await HeldChanges(git: f.git).rebuild(held, onto: moved, pr: f.pr)
        #expect(rebuilt == .outOfDate)
        #expect(try await refs(f) == [self.held(held.commit)])
    }

    // Someone else changed the held line too, so git's merge has a conflict.
    @Test func aRebuildWithAConflictIsOutOfDate() async throws {
        let f = try await PushTestRepo.make(files: ["b.txt": Self.lines])
        defer { f.remove() }
        let held = try await heldLineFive(f)
        let other = Self.lines.replacingOccurrences(of: "line 5\n", with: "line 5 elsewhere\n")
        let moved = try await move(f, ["b.txt": other])
        let rebuilt = try await HeldChanges(git: f.git).rebuild(held, onto: moved, pr: f.pr)
        #expect(rebuilt == .outOfDate)
        #expect(try await refs(f) == [self.held(held.commit)])
    }

    // Someone else renamed the held file: git carries the change over to the new name, so the
    // rebuild touches another path and is out of date.
    @Test func aRebuildThatTouchesAnotherPathIsOutOfDate() async throws {
        let f = try await PushTestRepo.make(files: ["b.txt": Self.lines])
        defer { f.remove() }
        let held = try await heldLineFive(f)
        let moved = try await move(f, ["b.txt": nil, "d.txt": Self.lines])
        let rebuilt = try await HeldChanges(git: f.git).rebuild(held, onto: moved, pr: f.pr)
        #expect(rebuilt == .outOfDate)
        #expect(try await refs(f) == [self.held(held.commit)])
    }

    // Prune drops the refs of PR 7 it isn't told to keep, but not a ref of PR 70 or a ref of PR 7
    // that no longer points at the commit its name gives.
    @Test func pruneDeletesOnlyTheRefsNotKept() async throws {
        let f = try await threeChanges()
        defer { f.remove() }
        let made = try await snapshot(f, try twoPlans())
        let other = try await otherRefs(f, made[1].commit)
        await HeldChanges(git: f.git).prune(f.pr, keeping: [made[0].commit])
        #expect(try await refs(f) == (other + [held(made[0].commit)]).sorted())
    }

    // Drop all takes every held ref of PR 7 and leaves PR 70's, and a moved ref, alone.
    @Test func dropAllDeletesEveryHeldRefOfThePR() async throws {
        let f = try await threeChanges()
        defer { f.remove() }
        let made = try await snapshot(f, try twoPlans())
        let other = try await otherRefs(f, made[1].commit)
        await HeldChanges(git: f.git).dropAll(f.pr)
        #expect(try await refs(f) == other.sorted())
        #expect(await HeldChanges(git: f.git).find(made[0].commit, pr: f.pr) == .gone)
    }

    // A patch is git's text as it is, whatever its size up to git's own limit, so one over the
    // 200,000 bytes the card used to cap it at still reads, and a commit that isn't there is
    // missing.
    @Test func aLargePatchReadsAndAMissingOneIsMissing() async throws {
        let f = try await PushTestRepo.make()
        defer { f.remove() }
        let big = (1...8_000).map { "a longer line of text, number \($0)\n" }.joined()
        try f.repo.write("big.txt", big, in: f.repo.worktree)
        try f.repo.write("a.txt", "held\n", in: f.repo.worktree)
        let made = try await snapshot(
            f,
            [
                HeldPlan(owner: try ReviewData.node("PRRT_1"), message: "big", paths: ["big.txt"]),
                HeldPlan(owner: try ReviewData.node("PRRT_2"), message: "a", paths: ["a.txt"]),
            ])
        let changes = HeldChanges(git: f.git)
        #expect(made[0].stat == DiffStat(files: 1, added: 8_000, removed: 0))
        guard case .text(let large) = await changes.patch(made[0], pr: f.pr) else {
            Issue.record("The large patch didn't read as text.")
            return
        }
        #expect(large.utf8.count > 200_000 && HeldPatch.stat(large) == made[0].stat)
        let plain = try await f.output(
            ["diff", f.head.hex, made[1].commit.hex, "--", "a.txt"], in: f.repo.clone)
        #expect(await changes.patch(made[1], pr: f.pr) == .text(plain + "\n"))
        var gone = made[1]
        gone.commit = try ReviewData.commit(String(repeating: "1", count: 40))
        #expect(await changes.patch(gone, pr: f.pr) == .missing)
        #expect(await changes.find(gone.commit, pr: f.pr) == .gone)
    }

    // A diff over git's output limit has no text and so no stat: Bifrost doesn't keep that
    // change, and its patch reads as an overflow.
    @Test func aDiffGitCantHandOverIsNotKept() async throws {
        let f = try await PushTestRepo.make()
        defer { f.remove() }
        try f.repo.write("a.txt", "held\n", in: f.repo.worktree)
        let owner = try ReviewData.node("PRRT_1")
        let plan = HeldPlan(owner: owner, message: "fix: a", paths: ["a.txt"])
        let git = RepoGit(
            path: testGit, environment: f.repo.env, layout: f.repo.layout,
            identity: GitTestRepo.identity, localRemotesForTestHome: true,
            runner: OverflowingDiff())
        let refused = await HeldChanges(git: git).snapshot([plan], head: f.head, pr: f.pr)
        guard case .failure(.git)? = refused[owner] else {
            Issue.record("The snapshot gave \(refused).")
            return
        }
        #expect(try await refs(f).isEmpty)
        #expect(try await staged(f) == "")
        let made = try await snapshot(f, [plan])
        #expect(await HeldChanges(git: git).patch(made[0], pr: f.pr) == .overflow)
    }

    // MARK: - Helpers

    // A repository whose worktree changes a.txt and b.txt and adds the workflow.
    private func threeChanges() async throws -> PushTestRepo {
        let f = try await PushTestRepo.make(files: ["b.txt": "two\n"])
        let worktree = f.repo.worktree
        try f.repo.write("a.txt", "fixed\n", in: worktree)
        try f.repo.write(Self.workflow, "on: push\n", in: worktree)
        try f.repo.write("b.txt", "held\n", in: worktree)
        return f
    }

    private func twoPlans() throws -> [HeldPlan] {
        [
            HeldPlan(
                owner: try ReviewData.node("PRRT_1"), message: "ci: run on push",
                paths: [Self.workflow]),
            HeldPlan(owner: try ReviewData.node("PRRT_2"), message: "fix: b", paths: ["b.txt"]),
        ]
    }

    // The held change of line 5 of b.txt.
    private func heldLineFive(_ f: PushTestRepo) async throws -> HeldChange {
        try f.repo.write("b.txt", Self.lineFive, in: f.repo.worktree)
        let plan = HeldPlan(
            owner: try ReviewData.node("PRRT_1"), message: "fix: line five", paths: ["b.txt"])
        return try #require(try await snapshot(f, [plan]).first)
    }

    // The snapshot of the plans, each of which has to succeed, in plan order.
    private func snapshot(_ f: PushTestRepo, _ plans: [HeldPlan]) async throws -> [HeldChange] {
        let made = await HeldChanges(git: f.git).snapshot(plans, head: f.head, pr: f.pr)
        #expect(made.count == plans.count)
        return try plans.map { try #require(made[$0.owner]).get() }
    }

    // Someone else's commit on feat, fetched into the clone as the new head.
    private func move(_ f: PushTestRepo, _ files: [String: String?]) async throws -> CommitID {
        try await f.commit(on: "feat", files)
        return try await f.fetch("feat", to: "refs/bifrost/pr/7")
    }

    // A ref of PR 70 and a ref of PR 7 named after the head that points at the commit instead,
    // made with plain git. The result is their names.
    private func otherRefs(_ f: PushTestRepo, _ commit: CommitID) async throws -> [String] {
        let names = [
            HeldRef(number: 70, commit: commit).name, HeldRef(number: 7, commit: f.head).name,
        ]
        for name in names { try await f.output(["update-ref", name, commit.hex], in: f.repo.clone) }
        return names
    }

    private func held(_ commit: CommitID) -> String { HeldRef(number: 7, commit: commit).name }

    // Every held ref of the clone, of any PR, by name.
    private func refs(_ f: PushTestRepo) async throws -> [String] {
        let listed = try await f.output(
            ["for-each-ref", "--format=%(refname)", "refs/bifrost/held/"], in: f.repo.clone)
        return listed.split(separator: "\n").map(String.init).sorted()
    }

    private func changed(_ f: PushTestRepo, from: CommitID, to: CommitID) async throws
        -> [String]
    {
        let listed = try await f.output(
            ["diff", "--name-only", from.hex, to.hex], in: f.repo.clone)
        return listed.split(separator: "\n").map(String.init)
    }

    private func parent(_ f: PushTestRepo, _ commit: CommitID) async throws -> String {
        try await f.output(["rev-parse", "\(commit.hex)^"], in: f.repo.clone)
    }

    // The paths whose index entry differs from the head: none when the index is at the head.
    private func staged(_ f: PushTestRepo) async throws -> String {
        try await f.output(["diff", "--cached", "--name-only", f.head.hex], in: f.repo.worktree)
    }
}

// The real git, except that a path diff goes over the output limit.
private struct OverflowingDiff: CommandRunner {
    func run(_ command: Command) async -> ExecResult {
        let args = command.arguments
        if args.contains("--literal-pathspecs"), args.contains("diff") {
            return ExecResult(.overflow, stderr: "The output is over the limit.")
        }
        return await ProcessRunner().run(command)
    }
}
