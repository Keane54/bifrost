// Feedback of the review window: what the agent found and needs, your draft, and the conversations
// (docs/behaviour/review-window.md, "Feedback").
import BifrostLook
import BifrostReviews
import SwiftUI

struct FeedbackView: View {
    let page: ReviewPage

    var body: some View {
        if page.isUnread || page.row == nil {
            // Overview says why, or still has what you've written.
            OverviewView(page: page)
        } else if let row = page.row {
            ScrollViewReader { scroll in
                ScrollView {
                    FeedbackContent(page: page).frame(maxWidth: .infinity)
                }
                // What you go to stops this far under the top.
                .contentMargins(.top, OverviewLook.top, for: .scrollContent)
                // A row of Overview led here, or a line of the panel, or a row or an alert in the
                // main window.
                .onChange(of: page.goal, initial: true) {
                    guard page.section == .feedback, let goal = page.goal else { return }
                    page.talkFolds.drawAll()
                    page.wanted = nil
                    show(goal, scroll)
                }
                .onChange(of: page.section) {
                    guard page.section == .feedback, let goal = page.goal else { return }
                    page.talkFolds.drawAll()
                    page.wanted = nil
                    show(goal, scroll)
                }
                // What Huginn's menu opens is under everything it found.
                .onChange(of: page.openLists) { old, new in
                    guard page.goal == nil, let list = new.subtracting(old).first else { return }
                    Task { scroll.scrollTo(list) }
                }
                .onChange(of: page.talkFolds.current) {
                    guard let id = page.talkFolds.current else { return }
                    scroll.scrollTo(id.text, anchor: .top)
                }
            }
            // Another pull request starts at the top.
            .id(row.id)
        }
    }

    // Scrolls to it. Everything it's under is opened first, and it's only there after the next
    // drawing.
    private func show(_ goal: ReviewGoal, _ scroll: ScrollViewProxy) {
        func go(to id: some Hashable & Sendable, _ anchor: UnitPoint = .top) {
            Task { scroll.scrollTo(id, anchor: anchor) }
        }
        // A little of what it's about stays above it.
        let within = UnitPoint(x: 0.5, y: 0.3)
        switch goal {
        case .conversation(let id):
            page.reveal(id.text)
            go(to: id.text)
        case .answer(let id):
            page.reveal(id.text)
            go(to: id.text)
            page.writing.reply(to: id)
        case .comment(let id):
            page.reveal(id)
            let agents = page.agentCards
            // A review that says nothing by itself has no card.
            let isThere = page.talkItems(page.talkCards, agents).contains { $0.id == id }
            go(to: isThere ? id : "talks")
        case .held(let id):
            page.reveal(id.place)
            go(to: page.place(of: id), within)
        case .questions:
            guard let next = page.nextQuestion else { break }
            let place = page.place(of: next)
            page.questions.ask(next, inCard: place == HuginnCard.place)
            page.reveal(next.place)
            go(to: place == HuginnCard.place ? place : next.place)
        case .finding(let id):
            let isThere = page.findings.open.contains { $0.id == id }
            if isThere { page.talkFolds.fold(.finding(id), false) }
            go(to: isThere ? FindingsView.box(id) : "findings")
        case .findings: go(to: "findings")
        // One that opens for it is scrolled to by that.
        case .rules, .unused:
            let list: HuginnListID = goal == .rules ? .rules : .unused
            if page.isOpen(list) { go(to: list, within) } else { page.open(list, true) }
        case .draft(let id):
            let isThere =
                id == ReviewWriting.summary
                ? page.hasDraftSummary : page.writing.note(id) != nil
            if isThere { page.talkFolds.fold(.draft(id), false) }
            go(to: isThere ? DraftView.row(id) : "draft")
        case .notes: go(to: "notes")
        // The page makes proposals the first of them, and the others aren't in Feedback.
        default: break
        }
    }
}

// Everything in the column, which comes in one go as it does on Overview. A test looks at it
// without the scrolling.
struct FeedbackContent: View {
    let page: ReviewPage

    var body: some View {
        VStack(alignment: .leading, spacing: 32) {
            if page.facts.isRead { parts } else { LoadingText() }
        }
        .font(OverviewLook.font(.name))
        .foregroundStyle(SoftLook.text.color)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(EdgeInsets(top: 28 - OverviewLook.top, leading: 24, bottom: 60, trailing: 24))
        .frame(maxWidth: OverviewLook.column + 48)
    }

    @ViewBuilder private var parts: some View {
        HuginnCard(page: page, section: .feedback).id(HuginnCard.place)
        StraysView(page: page)
        FindingsView(page: page).id("findings")
        DraftView(page: page).id("draft")
        TalksView(page: page).id("talks")
        WholeNotesView(page: page).id("notes")
        if page.hasNoFeedback {
            Text("No feedback").foregroundStyle(SoftLook.second.color)
        }
    }
}

extension ReviewPage {
    // Everything has been read and there's nothing to show for it. What's wrong with your draft is
    // said under the bar.
    var hasNoFeedback: Bool {
        guard case .whole(let talk, _) = facts.talk, !showsHuginn, agentWork?.needsYou == nil
        else { return false }
        return talk.threads.isEmpty && talkItems(TalkCard.all(talk), agentCards).isEmpty
            && strays.isEmpty && unsentRows == 0 && wholeNotes.isEmpty
    }
}
