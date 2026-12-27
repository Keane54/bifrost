// Your draft on Feedback: the summary, and every comment and fix that isn't on GitHub yet, each a
// row that opens in its place (docs/behaviour/review-window.md, "Your draft").
import AppKit
import BifrostFoundation
import BifrostLook
import BifrostReviews
import SwiftUI

// Your comments, wherever they are, so none is out of reach when its file isn't in the list. The
// replies are with their conversations, apart from the ones whose conversation has gone.
struct DraftView: View {
    let page: ReviewPage

    var body: some View {
        let (notes, lost) = (page.writing.draft.comments, page.writing.lostReplies)
        let edits = page.sent.lost
        let count = page.unsentRows
        if count > 0 {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    PartTitle("Your draft")
                    Text("\(count) not sent").foregroundStyle(SoftLook.second.color)
                }
                VStack(alignment: .leading, spacing: 0) {
                    HairLine()
                    if page.hasDraftSummary { summary }
                    ForEach(notes) { note($0) }
                    ForEach(page.writing.draft.fixes, id: \.id) { fix in
                        DraftFixRow(id: fix.id, page: page)
                    }
                    ForEach(lost) { reply in
                        DraftRow(
                            id: reply.id, name: "Reply", text: reply.text,
                            state: "Conversation deleted", isLost: true, page: page
                        ) {
                            Text("The conversation this answers was deleted on GitHub.")
                            DraftTextBody(
                                id: reply.id, text: reply.text, isFinished: reply.finished,
                                page: page, section: .feedback, label: "Reply")
                        }
                    }
                    ForEach(edits) { edit in
                        DraftRow(
                            id: edit.id, name: "Changed comment", text: edit.text,
                            state: "Comment deleted", isLost: true, page: page
                        ) {
                            LostEditView(edit: edit, page: page)
                        }
                    }
                }
            }
        }
    }

    // What to scroll to for one of them.
    static func row(_ id: UUID) -> String { "draft-\(id.uuidString)" }

    // What your draft says about the whole pull request.
    private var summary: some View {
        let findings = page.findings
        let (added, author) = (findings.inSummary, findings.summaryAuthor)
        let text = page.writing.draft.summary
        return DraftRow(
            id: ReviewWriting.summary, name: AgentReviewText.isAboutAll, text: text,
            author: author,
            // Of several there's no one answer.
            kind: added.count == 1 && !findings.hasAgentsSummary ? added[0].finding.kind : nil,
            page: page
        ) {
            DraftTextBody(
                id: ReviewWriting.summary, text: text, isFinished: true, page: page,
                section: .feedback, label: "Comment", author: author)
        }
    }

    // A finding you've added keeps its title, and anything else goes by its lines.
    private func note(_ note: DraftNote) -> some View {
        let author = page.findings.author(note)
        let place = WritingText.place(note.anchor.place)
        let words = AgentReviewText.parts(note.text)
        let title = note.finding == nil ? nil : words.title
        let isPlaced = page.writing.isPlaced(note)
        return DraftRow(
            id: note.id, name: title ?? place, text: title == nil ? note.text : "",
            place: title == nil ? nil : place, path: note.anchor.place.path,
            state: !isPlaced && page.writing.hasMoved
                ? "Outdated" : note.finished ? nil : "Unfinished",
            author: author, kind: note.finding.flatMap(page.findings.finding)?.finding.kind,
            page: page
        ) {
            NoteView(
                id: note.id, page: page, isInFeedback: true, shown: title.map { _ in words.text })
        }
    }
}

extension ReviewPage {
    var hasDraftSummary: Bool {
        !writing.draft.summary.trimmed().isEmpty || writing.isOpen(ReviewWriting.summary)
    }

    // How many rows your draft has in Feedback.
    var unsentRows: Int {
        writing.draft.comments.count + writing.draft.fixes.count + writing.lostReplies.count
            + sent.lost.count + (hasDraftSummary ? 1 : 0)
    }
}

// A fix that's pushed when you submit. The reply that goes with it is in its conversation.
private struct DraftFixRow: View {
    let id: NodeID
    let page: ReviewPage

    var body: some View {
        let (fixes, folds) = (page.fixes, page.talkFolds)
        let fix = fixes.all.first { $0.change.owner == id }
        let name = fix.map { FixText.name($0.change.message) }
        let isOpen = !folds.isFolded(.fix(id), usually: true)
        let canTakeOut = fixes.canTakeOut(id)
        let words = [name == nil ? nil : "Fix", canTakeOut ? nil : "Not fully sent"]
            .compactMap(\.self)
        VStack(alignment: .leading, spacing: 0) {
            PageRow(name: name ?? "Fix", isOpen: isOpen) {
                folds.fold(.fix(id), isOpen)
            } icon: {
                AgentMark()
            } aside: {
                ForEach(words, id: \.self) { word in
                    Text(word).foregroundStyle(SoftLook.second.color).fixedSize()
                }
            }
            .accessibilityLabel(([name ?? "Fix"] + words).joined(separator: ", "))
            if isOpen {
                VStack(alignment: .leading, spacing: WritingLook.space) {
                    SmallText(FixText.isIn(comments: fix.map(fixes.comments) ?? 0))
                    HStack(spacing: 7) {
                        if let fix { Button("View fix") { page.open(fix: fix.id) } }
                        Button("Remove") { fixes.takeOut(id) }.disabled(!canTakeOut)
                    }
                }
                .inRow()
            }
        }
    }
}

// One thing that isn't sent yet. A box you're typing in keeps it open.
private struct DraftRow<Inside: View>: View {
    let id: UUID
    let name: String
    let text: String
    var place: String?
    var path = ""
    var state: String?
    // There's nowhere left to send it, so it's open until you've dealt with it.
    var isLost = false
    var author: DraftAuthor?
    var kind: FindingKind?
    let page: ReviewPage
    @ViewBuilder let inside: Inside

    var body: some View {
        let hasBox = page.writing.hasBox(id)
        let isOpen = hasBox || !page.talkFolds.isFolded(.draft(id), usually: !isLost)
        let state = page.writing.isLocked(id) ? "Not fully sent" : state
        VStack(alignment: .leading, spacing: 0) {
            PageRow(
                name: name, summary: isOpen ? "" : AgentReviewText.firstLine(text.trimmed()),
                isOpen: isOpen
            ) {
                if !hasBox { page.talkFolds.fold(.draft(id), isOpen) }
            } icon: {
                if author == nil || author == .you {
                    OverviewIconView(icon: .talk, size: 14)
                } else {
                    AgentMark()
                }
            } aside: {
                if let state { Text(state).foregroundStyle(SoftLook.second.color).fixedSize() }
                if let place { RowPlace(text: place, path: path) }
                if let kind { KindText(kind: kind, isQuiet: true) }
                if let author { AuthorTag(author: author) }
            }
            .accessibilityLabel(
                [name, place, state, author?.rawValue].compactMap(\.self).joined(separator: ", "))
            .help(place == nil ? path : "")
            // Not on the whole of it, as a scroll view doesn't find that.
            .id(DraftView.row(id))
            if isOpen { VStack(alignment: .leading, spacing: WritingLook.space) { inside }.inRow() }
        }
    }
}
