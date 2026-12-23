// The one line under the failed checks of your pull request that says an agent could try to fix
// them (docs/behaviour/review-window.md, "Checks"). When it shows is in CITip.
import BifrostLook
import BifrostReviews
import SwiftUI

@MainActor
@Observable
package final class CISuggestion {
    // What a count is about. Another head or other failed jobs need another one.
    struct Failure: Equatable, Sendable {
        var pr: PRKey
        var head: CommitID
        var jobs: Set<String>
    }

    private var counted: (failure: Failure, commits: Int)?
    @ObservationIgnored private let links: ReviewPageLinks
    @ObservationIgnored private let files: FilesPage
    @ObservationIgnored private let facts: PRFacts
    @ObservationIgnored private let fixes: ReviewFixes

    init(links: ReviewPageLinks, files: FilesPage, facts: PRFacts, fixes: ReviewFixes) {
        self.links = links
        self.files = files
        self.facts = facts
        self.fixes = fixes
    }

    // The failure it may be about, or nil. An answer that's old says nothing about now, and with a
    // fix there already, an agent has been at it.
    var failure: Failure? {
        guard files.choices.hidesCITip != true, let pr = files.pr, links.offersCIFix(pr),
            !facts.isHeadOld, let head = facts.head?.value?.read, fixes.fix(for: CIHold.item) == nil
        else { return nil }
        let jobs = CITip.jobs(head, account: links.list().account)
        return jobs.isEmpty ? nil : Failure(pr: pr, head: head.head, jobs: jobs)
    }

    // On how many commits in a row it has failed, once that's enough to say so.
    package var commits: Int? {
        guard let counted, counted.failure == failure, counted.commits >= CITip.enough else {
            return nil
        }
        return counted.commits
    }

    // Asks GitHub about the commits before, once for each failure. With no answer nothing shows.
    package func look() async {
        guard let failure, counted?.failure != failure,
            let commits = try? await links.commitChecks(failure.pr)
        else { return }
        counted = (failure, CITip.failures(of: failure.jobs, in: commits, head: failure.head))
    }

    // For every pull request, and for good.
    package func hide() { files.choices.hidesCITip = true }

    package static func text(_ commits: Int) -> String {
        "CI has failed on \(commits) commits in a row. An agent can try to fix failing CI "
            + "automatically. It uses your plan."
    }
}

struct CISuggestionLine: View {
    let page: ReviewPage

    var body: some View {
        if let commits = page.suggestion.commits {
            VStack(alignment: .leading, spacing: 8) {
                Text(CISuggestion.text(commits)).look(.note, Look.second)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 16) {
                    Button("Open in Settings") { page.links.openCISetting() }
                        .buttonStyle(SheetButton(small: true))
                    Button("Don\u{2019}t show again") { page.suggestion.hide() }
                        .buttonStyle(QuietLink())
                }
            }
        }
    }
}
