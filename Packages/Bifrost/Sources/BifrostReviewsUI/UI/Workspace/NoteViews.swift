// Your private notes, in the panel at the right and under their lines
// (docs/behaviour/review-window.md, "Notes"). Each says that only you can see it, so it's never
// taken for a comment.
import BifrostLook
import BifrostReviews
import SwiftUI

struct PrivateNoteView: View {
    let id: UUID
    let page: ReviewPage
    let side: ReviewNotes.Side
    private var notes: ReviewNotes { page.notes }

    var body: some View {
        if let note = notes.note(id) {
            let spot = notes.spot(note)
            VStack(alignment: .leading, spacing: WritingLook.space) {
                // In Feedback the heading over them says all of that.
                if side != .feedback {
                    HStack(spacing: WritingLook.space) {
                        Text("Note").fontWeight(.medium)
                        Label(AgentReviewText.isPrivate, systemImage: "lock")
                            .foregroundStyle(WritingLook.dim)
                    }
                    lines(note, spot)
                }
                if notes.isOpen(id, in: side) { box } else { words(note, spot) }
            }
        }
    }

    // In the code it only says where it is when its line can't.
    @ViewBuilder private func lines(_ note: PrivateNote, _ spot: LineSpot) -> some View {
        let now: FindingPlace? = if case .placed(let place) = spot { place } else { nil }
        let isLost = spot == .changed || spot == .lost
        if let anchor = note.anchor {
            let place = now ?? anchor.place
            if side == .panel || isLost || place.startLine != nil || place.side == .left {
                HStack(spacing: WritingLook.space) {
                    Text(WritingText.place(place)).foregroundStyle(WritingLook.dim)
                        .help(place.path)
                    if side == .panel, let now, page.files.row(now.path) != nil {
                        Button("Open file") {
                            page.section = .files
                            page.files.go(
                                to: now, takesFocus: true, card: .privateNote(id))
                        }
                        .controlSize(.small)
                    }
                }
            }
            if isLost {
                Text(spot == .changed ? "Outdated" : "Written on \(anchor.commit.short)")
                Text(verbatim: anchor.text).font(WritingLook.code)
                    .foregroundStyle(WritingLook.dim).textSelection(.enabled)
            }
        } else {
            Text(AgentReviewText.isAboutAll).foregroundStyle(WritingLook.dim)
        }
    }

    @ViewBuilder private var box: some View {
        // An open box can be asked to take the focus again, and then it has to hear of it.
        let _ = page.writing.focus
        WritingField(
            text: { notes.note(id)?.text ?? "" }, wantsFocus: { page.writing.focus == id },
            label: "Note", type: { notes.type(id, $0) }, finish: { notes.close(id) },
            close: { notes.close(id) }, tookFocus: { page.writing.tookFocus(id) },
            foot: side == .feedback ? 44 : 0
        )
        .background(WritingLook.box)
        HStack(spacing: WritingLook.space) {
            Button("Close") { notes.close(id) }.help("Close and keep the note (Esc)")
            Spacer(minLength: 0)
            Button("Delete") { notes.delete(id) }
        }
        .controlSize(.small)
    }

    @ViewBuilder private func words(_ note: PrivateNote, _ spot: LineSpot) -> some View {
        let why = notes.whyNot(note)
        Text(verbatim: note.text).textSelection(.enabled)
        HStack(spacing: WritingLook.space) {
            Button("Edit") { notes.edit(id, in: side) }
            Button("Add to draft") {
                if spot == .whole { notes.addToSummary(id) } else { notes.addToReview(id) }
            }
            .help(why ?? WritingText.addToReviewTip)
            // The reason is only in the help, as it would be the same under each note of a merged
            // pull request.
            .disabled(why != nil || note.isNothing)
            Button("Delete") { notes.delete(id) }
        }
        .controlSize(.small)
    }
}

// The ones about the whole pull request, in Feedback.
struct WholeNotesView: View {
    let page: ReviewPage

    var body: some View {
        let notes = page.wholeNotes
        if !notes.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    PartTitle("Notes")
                    PrivateMark()
                }
                ForEach(notes) { note in
                    PrivateNoteView(id: note.id, page: page, side: .feedback)
                        .writingLook()
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(SoftLook.sideBar.color)
                        .border(Look.hairline.color)
                }
            }
        }
    }
}

extension ReviewPage {
    var wholeNotes: [PrivateNote] { notes.all.filter { $0.anchor == nil } }
}

// All of them, in the order you wrote them, under Private in the panel.
struct NotesView: View {
    let page: ReviewPage

    var body: some View {
        let notes = page.notes
        VStack(alignment: .leading, spacing: WritingLook.padding) {
            HStack {
                PartTitle("Notes")
                Spacer(minLength: 0)
                Button("Add note") { notes.writeOnAll() }
                    .buttonStyle(LookButtonStyle(style: QueueLook.style, small: true))
                    .disabled(notes.trouble != nil)
                    .help("Write a note about the whole pull request")
            }
            if let trouble = notes.trouble { Text(trouble) }
            if notes.all.isEmpty { Text("No private notes").foregroundStyle(SoftLook.second.color) }
            ForEach(notes.all) { note in
                PrivateNoteView(id: note.id, page: page, side: .panel)
                    .padding(WritingLook.padding)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(WritingLook.card)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
