import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

// What the review window reads of the pull request you have open (docs/behaviour/review-window.md,
// "What's read"), with the GitHub of the tests and a made-up repository.
@Suite("open pull request", .testTimeLimit)
struct OpenPRReaderTests {
    private func oid(_ digit: String) -> String { String(repeating: digit, count: 40) }

    // MARK: - How it is on GitHub

    private func answer(
        state: String = "OPEN", status: String = "BLOCKED", merge: [String: Any]? = nil
    ) throws -> Data {
        var pull: [String: Any] = [
            "state": state, "author": ["login": "user-a"], "headRefOid": oid("c"),
            "headRefName": "work", "baseRefName": "main", "baseRefOid": oid("a"),
            "isCrossRepository": false, "mergeable": "MERGEABLE", "mergeStateStatus": status,
            "reviewDecision": "REVIEW_REQUIRED", "viewerCanUpdateBranch": true,
            "isMergeQueueEnabled": false, "changedFiles": 12,
            "repository": ["defaultBranchRef": ["name": "main"], "databaseId": 5],
        ]
        pull["mergeCommit"] = merge ?? NSNull()
        pull["baseRef"] = ["target": ["oid": oid("b")]]
        return try JSONSerialization.data(
            withJSONObject: ["data": ["repository": ["pullRequest": pull]]])
    }

    private func merge(_ commit: String, parent: String) -> [String: Any] {
        ["oid": oid(commit), "parents": ["nodes": [["oid": oid(parent)]]]]
    }

    @MainActor
    @Test func theHeadHasWhatTheHeadReadHasAndTheMerge() throws {
        #expect(GitHubQuery(name: "", text: OpenPRReader.headText, variables: [:]).isRead)
        let open = try PRHead.decode(try answer()).get().head
        #expect(open.read.head.hex == oid("c") && open.read.baseRef == "main")
        #expect(open.repository == 5 && open.files == 12)
        #expect(OpenPRReader.headText.contains("baseRef { target { oid } }"))
        #expect(open.tip?.hex == oid("b") && open.read.base?.hex == oid("a"))
        #expect(open.status == .blocked && open.decision == .reviewRequired && open.merged == .no)
        // A word Bifrost doesn't know is no answer.
        #expect(try PRHead.decode(try answer(status: "NEW")).get().head.status == nil)
    }

    // Update branch is offered on what the window reads anyway, also while the merge waits for a
    // review. When GitHub leaves something out, that's no yes.
    @MainActor
    @Test func theHeadSaysWhetherTheBranchCanBeUpdated() throws {
        var head = try PRHead.decode(try answer()).get().head
        #expect(head.canUpdate == true && head.hasQueue == false)
        for status in [MergeStatus.behind, .blocked, .clean, .unstable] {
            head.status = status
            #expect(head.updateHold(isOwn: true) == nil)
            expectEqual(head.updateHold(isOwn: false), .notYours)
        }
        head.canUpdate = false
        expectEqual(head.updateHold(isOwn: true), .unavailable)
        head.status = .behind
        expectEqual(head.updateHold(isOwn: true), .notAllowed)
        head.canUpdate = nil
        expectEqual(head.updateHold(isOwn: true), .notKnown)
        head.canUpdate = true
        head.read.mergeable = .unknown
        expectEqual(head.updateHold(isOwn: true), .checking)
        head.hasQueue = true
        expectEqual(head.updateHold(isOwn: true), .queue("main"))
        head.status = .dirty
        expectEqual(head.updateHold(isOwn: true), .conflicts("main"))
        head.read.state = .merged
        expectEqual(head.updateHold(isOwn: true), .closed)
    }

    // GitHub gives null for the checks of a commit without any, and also when it couldn't get them.
    @Test func checksThatGitHubCouldNotGetAreNotNoChecks() throws {
        func answer(_ errors: [[String: Any]]) throws -> PRHead.Answer {
            let commit: [String: Any] = ["oid": oid("c"), "statusCheckRollup": NSNull()]
            let pull: [String: Any] = [
                "state": "OPEN", "headRefOid": oid("c"), "isCrossRepository": false,
                "reviewDecision": NSNull(), "commits": ["nodes": [["commit": commit]]],
            ]
            var whole: [String: Any] = ["data": ["repository": ["pullRequest": pull]]]
            if !errors.isEmpty { whole["errors"] = errors }
            return try PRHead.decode(try JSONSerialization.data(withJSONObject: whole)).get()
        }
        let none = try answer([])
        #expect(none.head.read.checks.verdict == .noChecks && !none.head.isPart)
        let part = try answer([["type": "SERVICE_UNAVAILABLE", "message": "Not now"], [:]])
        #expect(part.head.read.checks.verdict == .unread && part.head.isPart)
        expectEqual(part.errors, ["SERVICE_UNAVAILABLE", "no type"])
    }

    // Two failed runs with the same name, and a status that passed. The second list says which of
    // them are required, and the real one never depends on it.
    @Test func aCheckSaysWhetherItsRequired() throws {
        func run(_ id: Int, _ more: [String: Any]) -> [String: Any] {
            ["__typename": "CheckRun", "databaseId": id].merging(more) { $1 }
        }
        func status(_ more: [String: Any]) -> [String: Any] {
            ["__typename": "StatusContext", "context": "ci/legacy"].merging(more) { $1 }
        }
        func list(_ nodes: [Any]) -> [String: Any] {
            let contexts: [String: Any] = ["nodes": nodes, "pageInfo": ["hasNextPage": false]]
            let rollup: [String: Any] = ["state": "FAILURE", "contexts": contexts]
            return ["nodes": [["commit": ["oid": oid("c"), "statusCheckRollup": rollup]]]]
        }
        func answer(_ required: Any?, error path: [Any]? = nil) throws -> PRHead.Answer {
            let failed: [String: Any] = [
                "name": "test", "status": "COMPLETED", "conclusion": "FAILURE",
                "checkSuite": ["app": ["slug": "app-a"]],
            ]
            var pull: [String: Any] = [
                "state": "OPEN", "headRefOid": oid("c"), "isCrossRepository": false,
                "commits": list([run(1, failed), run(2, failed), status(["state": "SUCCESS"])]),
            ]
            pull["required"] = required
            var whole: [String: Any] = ["data": ["repository": ["pullRequest": pull]]]
            if let path {
                whole["errors"] = [["type": "FORBIDDEN", "message": "No", "path": path]]
            }
            return try PRHead.decode(try JSONSerialization.data(withJSONObject: whole)).get()
        }
        let yes = ["isRequired": true], no = ["isRequired": false]
        // In another order, as only the ID and the context count.
        let all = try answer(list([status(yes), run(2, no), run(1, yes)]))
        expectEqual(all.head.read.checks.checks.map(\.need), [.required, .notRequired, .required])
        #expect(!all.head.isPart && !all.faults.contains(.isRequired))

        // GitHub gives no null for the field, so an error in it takes that check out of the list.
        let place = ["repository", "pullRequest", "required", "nodes", 0, "commit"] as [Any]
        let part = try answer(list([NSNull(), run(2, no), status(yes)]), error: place)
        expectEqual(part.head.read.checks.checks.map(\.need), [.notKnown, .notRequired, .required])
        #expect(part.faults.contains(.isRequired) && part.errors.isEmpty && !part.head.isPart)

        // A list that ends early, one that isn't there, and a word in place of yes or no.
        let cut = try answer(list([run(1, yes)]))
        expectEqual(cut.head.read.checks.checks.map(\.need), [.required, .notKnown, .notKnown])
        for missing in [nil, NSNull(), list([]), list([run(1, ["isRequired": "yes"])])] as [Any?] {
            let checks = try answer(missing, error: place).head.read.checks
            expectEqual(checks.checks.map(\.need), [.notKnown, .notKnown, .notKnown])
        }

        // Nothing else about the checks is different, so an approval isn't either.
        for other in [part, cut] {
            var checks = other.head.read.checks
            for index in checks.checks.indices {
                checks.checks[index].need = all.head.read.checks.checks[index].need
            }
            #expect(checks == all.head.read.checks && !checks.cut)
        }
        // An error anywhere else still makes the answer a part.
        let elsewhere = try answer(
            list([run(1, yes)]), error: ["repository", "pullRequest", "reviewDecision"])
        #expect(elsewhere.head.isPart && elsewhere.errors == ["FORBIDDEN"])
    }

    // Only the open pull request asks for it, so the poll and the rounds stay as light as before.
    @MainActor
    @Test func onlyTheOpenOneAsksWhatsRequired() {
        expectEqual(OpenPRReader.headText.components(separatedBy: "isRequired(").count, 3)
        for text in [PollQuery.query.text, HeadQueries.text] {
            #expect(!text.contains("isRequired"))
        }
    }

    // The target as it was just before the merge, or nothing when nobody can tell.
    @Test func aMergedOneComesWithTheTargetFromBefore() throws {
        func merged(_ merge: [String: Any]?) throws -> PRNow.Merged {
            try PRHead.decode(try answer(state: "MERGED", merge: merge)).get().head.merged
        }
        let parent = try #require(CommitID(oid("b")))
        try expectEqual(merged(merge("d", parent: "b")), .into(parent))
        try expectEqual(merged(merge("c", parent: "b")), .unknown)
        try expectEqual(merged(nil), .unknown)
    }

    // MARK: - Its commits

    private func head(
        _ commit: CommitID, base: CommitID? = nil, target: String = "main",
        merged: PRNow.Merged = .no, tip: CommitID? = nil
    ) -> PRHead {
        PRHead(
            read: HeadRead(author: "user-a", head: commit, baseRef: target, base: base),
            merged: merged, tip: tip)
    }

    // A pull request with a commit of its own, on a target that went on after it. The clone is from
    // before both of those.
    private func behind(_ repo: DiffRepo) async throws -> (head: CommitID, tip: CommitID) {
        try repo.write("a.txt", "one\n")
        _ = try await repo.commit()
        try await repo.fetch()
        try await repo.run(["checkout", "-q", "-b", "work"])
        try repo.write("b.txt", "two\n")
        let head = try await repo.commit()
        try await repo.run(["update-ref", "refs/pull/7/head", head.hex])
        try await repo.run(["checkout", "-q", "main"])
        try repo.write("c.txt", "three\n")
        return (head, try await repo.commit())
    }

    // Each fetch is a trip to GitHub of more than a second, so nothing that's here already is
    // fetched again. GitHub's answer says which commit the target has, and one it left out is still
    // asked for. Asking whether a commit is here never brings it, as the second look would find it.
    @Test func whatsHereIsNotFetchedAgain() async throws {
        let runner = StepRunner()
        let repo = try await DiffRepo(runner: runner)
        let (pushed, tip) = try await behind(repo)
        let fetches = Recorder<String>()
        runner.onCommand { arguments, ended in
            if !ended, arguments.contains("fetch") { fetches.record(arguments.last ?? "") }
        }
        for commit in [pushed, tip, pushed, tip] {
            #expect(try await !repo.reader.isHere(commit))
        }
        #expect(fetches.values.isEmpty)
        for _ in 0..<2 {
            let now = try await repo.reader.now(repo.key, head(pushed, tip: tip))
            expectEqual(now, PRNow(key: repo.key, head: pushed, target: "main", tip: tip))
        }
        expectEqual(
            fetches.values.sorted(),
            [
                "+refs/heads/main:refs/bifrost/window-target/7",
                "+refs/pull/7/head:refs/bifrost/window/7",
            ])
        _ = try await repo.reader.now(repo.key, head(pushed))
        expectEqual(fetches.values.count, 3)
    }

    // The clone starts without the text of any file, and making the comparison brings what it
    // needs. So the lines are there at once after that, also with no network at all.
    @Test func theLinesComeWithTheComparison() async throws {
        let repo = try await DiffRepo()
        let long = (1...40).map { "line \($0)\n" }.joined()
        for name in ["changed", "gone", "edited", "moved"] {
            try repo.write("\(name).txt", name + "\n" + long)
        }
        let base = try await repo.commit()
        try repo.write("changed.txt", "new\n" + long)
        try repo.write("added.txt", "all of it\n")
        for name in ["gone", "edited", "moved"] { try repo.remove("\(name).txt") }
        try repo.write("to/edited.txt", "edited\n" + long + "and more\n")
        try repo.write("to/moved.txt", "moved\n" + long)
        let head = try await repo.commit()
        try await repo.fetch()
        let all = try await repo.all(head, base)
        expectEqual(
            all.files.map(\.path),
            ["added.txt", "changed.txt", "gone.txt", "to/edited.txt", "to/moved.txt"])
        try FileManager.default.moveItem(atPath: repo.work, toPath: repo.work + "-away")
        for file in all.files {
            let diff = try await repo.reader.diff(file, in: all)
            #expect(diff.kind == .text, "\(file.path)")
        }
    }

    // The one doesn't wait for the other.
    @Test func theHeadAndTheTargetAreFetchedAtOnce() async throws {
        let runner = StepRunner()
        let repo = try await DiffRepo(runner: runner)
        let (pushed, tip) = try await behind(repo)
        let (started, both) = (Recorder<Bool>(), TestSignal())
        runner.onCommand { arguments, ended in
            guard !ended, arguments.contains("fetch") else { return }
            started.record(true)
            if started.values.count == 2 { both.send() }
            #expect(await both.value(within: testWaitLimit))
        }
        let now = try await repo.reader.now(repo.key, head(pushed, tip: tip))
        #expect(now.head == pushed && now.tip == tip)
    }

    @Test func aPushIsFetchedForTheComparison() async throws {
        let repo = try await DiffRepo()
        let pr = try #require(PRKey(text: "owner-a/repo-a#7"))
        try repo.write("a.txt", "one\n")
        let old = try await repo.commit()
        // The clone is from before the push and before main went on.
        try await repo.fetch()
        try await repo.run(["checkout", "-q", "-b", "work"])
        try repo.write("b.txt", "two\n")
        let pushed = try await repo.commit()
        try await repo.run(["update-ref", "refs/pull/7/head", pushed.hex])
        try await repo.run(["checkout", "-q", "main"])
        try repo.write("c.txt", "three\n")
        let tip = try await repo.commit()

        let now = try await repo.reader.now(pr, head(pushed))
        expectEqual(now, PRNow(key: pr, head: pushed, target: "main", tip: tip))
        let all = try await repo.reader.compare(now, .all, saved: SavedReview())
        expectEqual(all.files.map(\.path), ["b.txt"])

        // The target's branch is gone, and GitHub still says which commit it was.
        let gone = try await repo.reader.now(pr, head(pushed, base: old, target: "gone"))
        #expect(gone.tip == old && gone.target == "gone")
        // Merged with a commit that's here, and with one that nobody has.
        let into = try await repo.reader.now(pr, head(pushed, merged: .into(old)))
        #expect(into.merged == .into(old) && into.tip == old)
        let lost = try #require(CommitID(oid("e")))
        try await expectEqual(
            repo.reader.now(pr, head(pushed, merged: .into(lost))).merged, .unknown)
        await #expect(throws: RepoError.self) { try await repo.reader.now(pr, head(lost)) }
    }
}
