// Fix with Huginn in Checks (docs/behaviour/review-window.md, "Checks"): whether it's there, why
// it's off, and the click. The rules are in CIAskRule.
import BifrostLook
import BifrostReviews
import SwiftUI

// What it asks the rounds for.
package struct CheckFixer {
    // Why no round can start for these checks, or nil.
    var off: @MainActor (PRKey, HeadRead) -> CIAskOff?
    // Starts one for the commit, and gives back why it didn't.
    var start: @MainActor (PRKey, CommitID) async -> CIAskOff?

    package init(
        off: @escaping @MainActor (PRKey, HeadRead) -> CIAskOff?,
        start: @escaping @MainActor (PRKey, CommitID) async -> CIAskOff?
    ) {
        self.off = off
        self.start = start
    }
}

@MainActor
@Observable
package final class AgentFix {
    // The clicks that are on their way, and why the last one for a commit started nothing. They
    // stay while you're somewhere else, or you'd think that the agent is at it.
    package private(set) var starting: Set<PRKey> = []
    private var trouble: [PRKey: (head: CommitID, why: CIAskOff)] = [:]
    @ObservationIgnored private let links: ReviewPageLinks
    @ObservationIgnored private let files: FilesPage
    @ObservationIgnored private let facts: PRFacts

    init(links: ReviewPageLinks, files: FilesPage, facts: PRFacts) {
        self.links = links
        self.files = files
        self.facts = facts
    }

    private var read: HeadRead? {
        guard let read = facts.head?.value?.read,
            CIAskRule.isOffered(read, account: links.list().account)
        else { return nil }
        return read
    }

    package var isOffered: Bool { links.fixer() != nil && read != nil }

    // Why it's off, or nil.
    package var off: CIAskOff? {
        guard let pr = files.pr, let read else { return nil }
        return links.fixer()?.off(pr, read)
    }

    private var isStarting: Bool { files.pr.map(starting.contains) ?? false }

    package var canPress: Bool {
        isOffered && facts.isHeadNew && !isStarting && off == nil
    }

    // What there is to say beside the button's name. What stands in the way comes first.
    package var note: CIAskOff? {
        guard isOffered else { return nil }
        if let off { return off }
        guard let last = files.pr.flatMap({ trouble[$0] }), last.head == read?.head else {
            return nil
        }
        return last.why
    }

    package func press() async {
        guard canPress, let pr = files.pr, let head = read?.head, let fixer = links.fixer()
        else { return }
        starting.insert(pr)
        defer { starting.remove(pr) }
        trouble[pr] = nil
        guard let why = await fixer.start(pr, head) else { return }
        trouble[pr] = (head, why)
        // What's up is old then. Another one that's open by now has nothing to do with it.
        if why == .changed, files.pr == pr { facts.read() }
    }
}

struct AgentFixButton: View {
    let page: ReviewPage

    var body: some View {
        if page.agentFix.isOffered {
            Button {
                Task { await page.agentFix.press() }
            } label: {
                HStack(spacing: AgentLook.gap) {
                    AgentIcon(icon: .agent, size: AgentLook.icon)
                    Text("Fix with Huginn")
                }
            }
            .buttonStyle(AgentButtonStyle(isSmall: true))
            .disabled(!page.agentFix.canPress)
            .help(
                page.agentFix.note?.message
                    ?? "Huginn looks into the failed jobs. A fix waits for your review.")
        }
    }
}

// How far it is, or why the last press came to nothing. Why the button is off is in its tip.
struct AgentFixLine: View {
    let page: ReviewPage

    var body: some View {
        if let note = page.agentFix.note, let icon = Self.icon(note) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                StateIcon(state: icon).onTextLine()
                Text("Fix with Huginn").font(OverviewLook.font(.name, .semibold)).fixedSize()
                Text(note.message).foregroundStyle(SoftLook.second.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 10)
            .accessibilityElement(children: .combine)
        }
    }

    private static func icon(_ note: CIAskOff) -> MergeNeed.State? {
        switch note {
        case .queued, .fixing: .running
        case .changed, .failed: .warning
        default: nil
        }
    }
}
