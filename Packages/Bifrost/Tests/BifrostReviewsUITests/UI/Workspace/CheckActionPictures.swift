// With BIFROST_PICTURES=1 this saves Re-run failed and Fix with Huginn in each of their states,
// beside the ones of CheckPictures.
import BifrostReviewsTestSupport
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews
@testable import BifrostReviewsUI

@MainActor
@Suite(
    "pictures of what Checks can do", .serialized, .tags(.window),
    .enabled(if: ProcessInfo.processInfo.environment["BIFROST_PICTURES"] == "1"))
struct CheckActionPictures {
    // A short log under each check, so the picture looks like the page does.
    private func save(_ name: String, width: Double = 900, _ workspace: Workspace) async throws {
        workspace.links.checkLog = { _, _ in
            CheckPictures.log(
                "types", "src/other.ts(3,14): error TS2304: Cannot find name 'rate'.",
                files: ["src/other.ts"], time: 9)
        }
        try await CheckPictures.save(name, width: width, height: 560, workspace.page)
    }

    @Test func rerun() async throws {
        let ready = try await RerunModelTests.Fixture()
        await ready.model.look()
        try await save("rerun-ready", ready.workspace)

        let still = try await RerunModelTests.Fixture()
        still.show(1011, "test", isDone: false)
        still.show(1012, "lint", isDone: false)
        await still.model.look()
        try await save("rerun-others-run", still.workspace)

        let part = try await RerunModelTests.Fixture()
        await part.model.look()
        part.github.queued[FakeGitHub.rerunKey] = [
            .success(Data()),
            .failure(.refused("Must have admin rights to Repository. (HTTP 403)")),
        ]
        await part.press()
        try await save("rerun-one-refused", part.workspace)

        let doubt = try await RerunModelTests.Fixture()
        await doubt.model.look()
        doubt.github.answers[FakeGitHub.rerunKey] = .failure(.timedOut)
        await doubt.press()
        try await save("rerun-no-answer", doubt.workspace)

        let moved = try await RerunModelTests.Fixture()
        await moved.model.look()
        moved.showHead([11, 12], head: "c")
        await moved.press()
        try await save("rerun-checks-changed", moved.workspace)
    }

    @Test(arguments: [
        ("ready", nil), ("fork", .fork), ("conflicts", .conflicts), ("unpushed", .unpushed),
        ("busy", .busy), ("queued", .queued), ("fixing", .fixing), ("limit", .limit),
    ] as [(String, CIAskOff?)])
    func fixWithAgent(_ name: String, _ off: CIAskOff?) async throws {
        let f = try await AgentFixTests.Fixture(off)
        try await save("agent-\(name)", f.workspace)
    }

    @Test func fixWithAgentAfterAPress() async throws {
        let f = try await AgentFixTests.Fixture()
        f.answer = .failed(.timedOut)
        await f.fix.press()
        try await save("agent-no-answer", f.workspace)
    }

    // Both buttons, as on your own pull request, and in a narrow window.
    @Test func both() async throws {
        let f = try await RerunModelTests.Fixture()
        f.workspace.source.list.account = "user-a"
        f.workspace.links.fixer = {
            CheckFixer(off: { _, _ in nil }, start: { _, _ in nil })
        }
        await f.model.look()
        try await save("both", f.workspace)
        try await save("both-narrow", width: 520, f.workspace)
    }
}
