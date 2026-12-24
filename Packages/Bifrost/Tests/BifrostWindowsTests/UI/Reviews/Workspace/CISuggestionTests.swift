import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews
@testable import BifrostWindows

// The line under the failed checks of your pull request (docs/behaviour/review-window.md,
// "Checks"). Which failures count is in CITipTests.
@Suite("the suggestion about failing CI", .testTimeLimit)
@MainActor
final class CISuggestionTests {
    private let workspace: Workspace
    private var suggestion: CISuggestion { workspace.page.suggestion }
    private var isOffered = true
    // On how many commits the job failed, the head included. nil: GitHub gives no answer.
    private var failures: Int? = 3
    private var reads = 0

    init() throws {
        workspace = try Workspace()
        let job = HeadCheck(
            name: "test", outcome: .failed("FAILURE"),
            source: .actions(job: try #require(JobID(1)), run: try #require(RunID(1))),
            need: .required)
        workspace.head.read.checks = HeadChecks(rollup: .failing, checks: [job], onHead: true)
        workspace.source.list.account = "user-a"
        let head = workspace.head.read.head
        workspace.links.offersCIFix = { [weak self] _ in self?.isOffered ?? false }
        workspace.links.commitChecks = { [weak self] _ in
            guard let self else { throw Workspace.NotThere() }
            reads += 1
            guard let failures else { throw Workspace.NotThere() }
            let before = (1..<failures).compactMap {
                CommitID(String(repeating: "\($0)", count: 40))
            }
            return (before + [head]).map { CommitChecks(commit: $0, checks: [job]) }
        }
    }

    // What shows once the pull request is open and Checks has asked.
    private func look() async throws -> Int? {
        workspace.page.open(try Workspace.key(1))
        _ = try? await workspace.page.facts.headRead?.value
        // It's open already the second time, and only a look at GitHub reads it again.
        await workspace.poll()
        await suggestion.look()
        return suggestion.commits
    }

    @Test func itShowsAfterThreeCommitsInARow() async throws {
        try await expectEqual(look(), 3)
        expectEqual(
            CISuggestion.text(3),
            "CI has failed on 3 commits in a row. An agent can try to fix failing CI "
                + "automatically. It uses your plan.")
        // The next looks at GitHub find the same failure, so nothing's asked again.
        await workspace.poll()
        await suggestion.look()
        #expect(suggestion.commits == 3 && reads == 1)
    }

    @Test func itDoesNotShowAfterTwo() async throws {
        failures = 2
        #expect(try await look() == nil)
        expectEqual(reads, 1)
    }

    @Test func itAsksNothingWhereItWouldNotShow() async throws {
        isOffered = false
        #expect(try await look() == nil)
        isOffered = true
        workspace.source.list.account = "user-b"
        #expect(try await look() == nil)
        workspace.source.list.account = "user-a"
        workspace.head.read.checks.rollup = .running
        #expect(try await look() == nil)
        expectEqual(reads, 0)
    }

    @Test func withNoAnswerNothingShows() async throws {
        failures = nil
        #expect(try await look() == nil)
    }

    // It goes the moment the setting's on, or the checks pass.
    @Test func itGoesWhenThereIsNothingToSuggest() async throws {
        try await expectEqual(look(), 3)
        isOffered = false
        #expect(suggestion.commits == nil)
        isOffered = true
        expectEqual(suggestion.commits, 3)
        workspace.head.read.checks = HeadChecks(rollup: .passed, onHead: true)
        await workspace.poll()
        #expect(suggestion.commits == nil)
    }

    @Test func doNotShowAgainIsForGood() async throws {
        try await expectEqual(look(), 3)
        suggestion.hide()
        #expect(suggestion.commits == nil)
        // Another pull request, and the window after a restart with what was saved.
        workspace.page.open(try Workspace.key(2))
        _ = try? await workspace.page.facts.headRead?.value
        await suggestion.look()
        #expect(suggestion.commits == nil && reads == 1)
        let kept = try JSONEncoder().encode(try #require(workspace.kept.last))
        workspace.links.choices = {
            (try? JSONDecoder().decode(ReviewChoices.self, from: kept)) ?? ReviewChoices()
        }
        let again = ReviewPage(
            links: workspace.links, clock: workspace.clock, now: { Workspace.now })
        again.open(try Workspace.key(1))
        _ = try? await again.facts.headRead?.value
        await again.suggestion.look()
        #expect(again.suggestion.commits == nil && reads == 1)
    }

    // The choices of an older Bifrost don't have it, and still open.
    @Test func olderChoicesStillOpen() throws {
        let old = Data(#"{"sideBySide":true,"byPath":false,"codeSize":14}"#.utf8)
        let choices = try JSONDecoder().decode(ReviewChoices.self, from: old)
        #expect(choices.sideBySide && choices.codeSize == 14 && choices.hidesCITip == nil)
    }
}
