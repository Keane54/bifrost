// The panel at the right: what's been said, what you've written and not sent, and what only you can
// see (docs/behaviour/review-window.md, "The bar and the panels"). Conversations, comments and
// findings are lines that take you to their place in the code, or in Feedback when they have none,
// and the panel never has a box of theirs, so no text is on the screen twice. Notes are here whole.
import BifrostFoundation
import BifrostLook
import BifrostReviews
import SwiftUI

package enum PanelTab: String, CaseIterable, Sendable {
    case conversations = "Conversations"
    case draft = "Draft"
    case mine = "Private"
}

struct PanelLine: Equatable, Identifiable {
    var id: String
    var icon: OverviewIcon
    var name: String
    var place: String?
    var text: String
    // "Resolved", or that it isn't finished.
    var state: String?
    var goal: ReviewGoal
    // Whose words a comment of your draft has.
    var author: DraftAuthor?
}

extension ReviewPage {
    // The ones that are still open first, each in the order they began.
    var talkLines: [PanelLine] {
        let all = facts.talk?.value.map(PRText.talks) ?? []
        return (all.filter { !$0.isResolved } + all.filter(\.isResolved)).map { talk in
            PanelLine(
                id: talk.id, icon: .talk, name: talk.said.first?.author ?? "", place: talk.place,
                text: PRText.line(talk.said.first?.text ?? ""),
                state: talk.isResolved ? "Resolved" : nil,
                goal: talk.conversation.map { .conversation($0) } ?? .comment(talk.id))
        }
    }

    var draftLines: [PanelLine] {
        let draft = writing.draft
        let comments = draft.comments.map { note in
            PanelLine(
                id: note.id.uuidString, icon: .talk, name: "Comment",
                place: WritingText.place(note.anchor.place), text: PRText.line(note.text),
                state: note.finished ? nil : "Unfinished", goal: .draft(note.id),
                author: findings.author(note))
        }
        let replies = draft.replies.map { reply in
            PanelLine(
                id: reply.id.uuidString, icon: .talk, name: "Reply",
                place: writing.thread(reply.conversation).flatMap { PRText.talk($0).place },
                text: PRText.line(reply.text),
                state: reply.finished ? nil : "Unfinished", goal: .conversation(reply.conversation))
        }
        let ticks = draft.resolves.map { tick in
            let talk = writing.thread(tick.conversation).map { PRText.talk($0) }
            return PanelLine(
                id: "resolve-\(tick.conversation.text)", icon: .passed, name: "Resolve",
                place: talk?.place, text: PRText.line(talk?.said.first?.text ?? ""),
                goal: .conversation(tick.conversation))
        }
        let fixes = draft.fixes.map { fix in
            let known = self.fixes.all.first { $0.change.owner == fix.id }
            return PanelLine(
                id: "fix-\(fix.id.text)", icon: .agent, name: "Fix",
                text: known.map { FixText.name($0.change.message) } ?? "",
                goal: known.map { .fix($0.id) } ?? .submit)
        }
        let summary = PRText.line(draft.summary)
        return comments + replies + ticks + fixes
            + (summary.isEmpty
                ? []
                : [
                    PanelLine(
                        id: "summary", icon: .talk, name: "Comment",
                        place: AgentReviewText.isAboutAll, text: summary,
                        goal: .draft(ReviewWriting.summary), author: findings.summaryAuthor)
                ])
    }

    var findingLines: [PanelLine] {
        findings.open.map { saved in
            PanelLine(
                id: saved.id, icon: .agent, name: "Finding",
                place: saved.finding.place.map(WritingText.place),
                text: PRText.line(saved.current.body), goal: .finding(saved.id))
        }
    }

    // Its place in the code, or else Feedback, which goes to it once it's up.
    func follow(_ goal: ReviewGoal) {
        switch goal {
        case .fix(let id): return open(fix: id)
        case .submit: return submitReview()
        default: if showInCode(goal) { return }
        }
        go(goal)
    }

    // Goes to Files with this list beside the code.
    func showPanel(_ tab: PanelTab) {
        wantsTable = false
        closePage()
        section = .files
        panelTab = tab
        if !showsPanel { togglePanel() }
    }

    // What you've written, from a row or an alert in the main window. Feedback has all of your
    // draft, and the panel has your notes.
    func showWritten() {
        let hasNotes = notes.all.contains { !$0.isNothing }
        guard writing.draft.isSpent, hasNotes else { return showInFeedback(writtenGoal) }
        showPanel(.mine)
    }

    // The replies and the ticks are with their conversations.
    private var writtenGoal: ReviewGoal {
        let draft = writing.draft
        let own = draft.comments.first { !$0.text.trimmed().isEmpty }?.id
        let talk = draft.replies.first { !$0.text.trimmed().isEmpty }?.conversation
        if own == nil, draft.summary.trimmed().isEmpty,
            let talk = talk ?? draft.resolves.first?.conversation
        {
            return .conversation(talk)
        }
        return .draft(own ?? ReviewWriting.summary)
    }

    // false: it isn't in the code, or its lines aren't there any more.
    func showInCode(_ goal: ReviewGoal) -> Bool {
        switch goal {
        case .conversation(let id), .answer(let id): return showInCode(id)
        case .finding(let id):
            guard let saved = findings.finding(id), case .placed(let place) = findings.spot(saved)
            else { return false }
            // It's one line there until it's opened.
            findings.unfold(id)
            return showInCode(place, .finding(id))
        case .draft(let id):
            guard let note = writing.note(id), writing.isPlaced(note) else { return false }
            return showInCode(note.anchor.place, .note(id))
        default: return false
        }
    }
}

struct PanelView: View {
    let page: ReviewPage

    var body: some View {
        if page.pr != nil {
            let lines = lines
            VStack(spacing: 0) {
                PanelTabs(
                    picked: page.panelTab,
                    counts: PanelTab.allCases.map { ($0, count($0)) }
                ) { page.panelTab = $0 }
                HairLine()
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(lines) { line in
                            PanelLineView(line: line) { page.follow(line.goal) }
                            HairLine()
                        }
                        if page.panelTab == .mine {
                            NotesView(page: page)
                        } else if lines.isEmpty {
                            Text(nothing).foregroundStyle(SoftLook.second.color).padding(14)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                // Another pull request or another list starts at the top.
                .id("\(page.pr?.text ?? "") \(page.panelTab.rawValue)")
            }
            .font(QueueLook.font(.name))
            .foregroundStyle(SoftLook.text.color)
            .background(SoftLook.sideBar.color)
        }
    }

    private var lines: [PanelLine] {
        switch page.panelTab {
        case .conversations: page.talkLines
        case .draft: page.draftLines
        case .mine: page.findingLines
        }
    }

    private var nothing: String {
        if page.panelTab == .draft { return "Nothing in your draft" }
        return switch page.facts.talk {
        case nil: "Loading conversations\u{2026}"
        case .unread: "Couldn\u{2019}t load conversations"
        case .whole, .part: "No conversations"
        }
    }

    private func count(_ tab: PanelTab) -> Int {
        switch tab {
        case .conversations: page.talkLines.count { $0.state == nil }
        case .draft: page.draftLines.count
        case .mine: page.findingLines.count + page.notes.all.count
        }
    }

}

// The three tabs over the panel. None of them wraps or is cut off, down to the panel's narrowest.
struct PanelTabs: View {
    // The narrowest the panel gets, which has room for them with two figures on each.
    static let least = 300.0

    let picked: PanelTab
    let counts: [(tab: PanelTab, count: Int)]
    let pick: (PanelTab) -> Void

    var body: some View {
        SharedRow { ForEach(counts, id: \.tab) { tab($0.tab, $0.count) } }
            .frame(height: 32)
    }

    private func tab(_ tab: PanelTab, _ count: Int) -> some View {
        let isOn = picked == tab
        return Button {
            pick(tab)
        } label: {
            HStack(spacing: 5) {
                Text(tab.rawValue)
                if count > 0 {
                    Text(count > 99 ? "99+" : "\(count)").font(QueueLook.font(.second))
                        .foregroundStyle(SoftLook.second.color)
                }
            }
            .fixedSize()
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(TabStyle(isOn: isOn))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

// Side by side over the whole width. Each has the room its words need and an equal part of the
// rest.
private struct SharedRow: Layout {
    func sizeThatFits(
        proposal size: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) -> CGSize {
        let own = subviews.map { $0.sizeThatFits(.unspecified) }
        return CGSize(
            width: max(size.width ?? 0, own.map(\.width).reduce(0, +)),
            height: size.height ?? own.map(\.height).max() ?? 0)
    }

    func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
    ) {
        let widths = subviews.map { $0.sizeThatFits(.unspecified).width }
        let spare = max(0, bounds.width - widths.reduce(0, +)) / CGFloat(max(1, widths.count))
        var x = bounds.minX
        for (view, width) in zip(subviews, widths) {
            view.place(
                at: CGPoint(x: x, y: bounds.minY),
                proposal: ProposedViewSize(width: width + spare, height: bounds.height))
            x += width + spare
        }
    }
}

private struct PanelLineView: View {
    let line: PanelLine
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(alignment: .top, spacing: 8) {
                OverviewIconView(icon: line.icon, size: 14).padding(.top, 2)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 8) {
                        if let author = line.author {
                            AuthorTag(author: author)
                                .accessibilityLabel("\(line.name), \(author.rawValue)")
                        } else {
                            Text(line.name).font(QueueLook.font(.name, .semibold)).lineLimit(1)
                                .foregroundStyle(SoftLook.text.color)
                        }
                        Spacer(minLength: 0)
                        if let state = line.state {
                            Text(state).font(QueueLook.font(.second)).fixedSize()
                        }
                    }
                    if let place = line.place {
                        Text(place).font(QueueLook.font(.second)).lineLimit(1)
                            .truncationMode(.middle).help(place)
                    }
                    Text(verbatim: line.text).font(QueueLook.font(.note)).lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(QuietLink(isPlain: true))
    }
}
