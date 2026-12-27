// Edit and Delete under a comment you've sent
// (docs/behaviour/review-window.md, "Changing what you've sent"). All they know is in SentComments.
import BifrostLook
import BifrostReviews
import SwiftUI

package enum SentText {
    // Under the box, as this doesn't wait for your submission.
    package static let audience = "Changes on GitHub straight away."
    package static let changed =
        "This comment has changed on GitHub since you started. It says now:"
    // The question has the words in it, up to here.
    package static let mostOfAQuestion = 400

    package static func question(_ text: String) -> String {
        let text = PRText.body(text)
        let some = text.prefix(mostOfAQuestion)
        return "\(some)\(some.count < text.count ? "\u{2026}" : "")\n\nThis can\u{2019}t be undone."
    }
}

struct SentCommentView: View {
    let id: NodeID
    let page: ReviewPage
    // The other view has the same comment and stays alive behind the one in front.
    let section: ReviewSection
    // The words in the question about Delete, as they were when it was asked.
    @State private var asking: String?
    private var sent: SentComments { page.sent }

    var body: some View {
        // Only the one you're changing reads what you type.
        let edit = page.writing.answers.edited.contains(id) ? sent.edit(of: id) : nil
        let (message, isBusy) = (sent.message(id), sent.isBusy(id))
        if edit != nil || message != nil || sent.canEdit(id) || sent.canDelete(id) {
            VStack(alignment: .leading, spacing: WritingLook.space) {
                if let edit { self.edit(edit) }
                HStack(spacing: WritingLook.space) {
                    if sent.isInDoubt(id) {
                        Button("Check again") { sent.checkAgain() }
                    } else {
                        if edit == nil, sent.canEdit(id) {
                            Button("Edit") { sent.edit(id) }
                        }
                        if edit == nil, sent.canDelete(id) {
                            Button("Delete") { asking = sent.text(id) }
                        }
                    }
                }
                .disabled(isBusy)
                if let message { SmallText(message) }
            }
            .writingLook()
            .alert("Delete this comment?", isPresented: isAsking, presenting: asking) { text in
                Button("Delete", role: .destructive) {
                    sent.delete(id, text: text, click: UserClick())
                }
                // Return never deletes. Without this it could be the first button's.
                Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
            } message: { text in
                Text(verbatim: SentText.question(text))
            }
        }
    }

    private var isAsking: Binding<Bool> {
        Binding(get: { asking != nil }, set: { if !$0 { asking = nil } })
    }

    @ViewBuilder private func edit(_ edit: CommentEdit) -> some View {
        let theirs = sent.theirs(edit)
        if let theirs {
            Text(SentText.changed)
            Prose(theirs, isQuiet: true)
        }
        let isOpen = sent.isOpen(edit) && page.section == section
        if isOpen {
            // An open box can be asked to take the focus again, and then it has to hear of it.
            let _ = page.writing.focus
            WritingField(
                text: { sent.edit(of: id)?.text ?? "" },
                wantsFocus: { page.writing.focus == edit.id }, label: "Edit comment",
                type: { sent.type(edit.id, $0) },
                // Cmd+Return adds to the draft elsewhere. This would be public at once, so it
                // takes the button.
                finish: {}, close: { sent.close(edit.id) },
                tookFocus: { page.writing.tookFocus(edit.id) }, box: edit.id
            )
            .background(WritingLook.box)
            SmallText(SentText.audience)
        } else {
            SmallText("Your change, not sent")
            Prose(edit.text)
        }
        HStack(spacing: WritingLook.space) {
            if sent.canEdit(id), !sent.isInDoubt(id) {
                Button(theirs == nil ? "Update comment" : "Replace with yours") {
                    sent.save(edit, over: theirs, click: UserClick())
                }
                .disabled(edit.isNothing || sent.isBusy(id))
            }
            if isOpen {
                Button("Close") { sent.close(edit.id) }.help("Close and keep the text (Esc)")
            } else {
                Button("Edit") { sent.edit(id) }
            }
            Spacer(minLength: 0)
            Button("Discard change") { sent.discard(edit.id) }
        }
    }
}

// In Feedback: new words for a comment that isn't there any more.
struct LostEditView: View {
    let edit: CommentEdit
    let page: ReviewPage

    var body: some View {
        VStack(alignment: .leading, spacing: WritingLook.space) {
            Text("The comment you were changing was deleted on GitHub.")
            Prose(edit.text)
            HStack(spacing: WritingLook.space) {
                Button("Copy") { page.links.copy(edit.text) }
                Button("Discard change") { page.sent.discard(edit.id) }
            }
        }
        .writingLook()
    }
}
