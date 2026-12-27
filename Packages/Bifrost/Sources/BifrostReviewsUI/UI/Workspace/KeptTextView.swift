// A pull request that none of your lists has any more, opened for what you wrote about it
// (docs/behaviour/review-window.md, "One that left your lists"). There may be nothing left of it on
// GitHub to read, so all of it is here as plain text, to copy or to delete.
import BifrostLook
import BifrostReviews
import SwiftUI

struct KeptTextView: View {
    static let isGone = "No longer in your lists."

    let page: ReviewPage
    let pr: PRKey
    @State private var asks = false

    var body: some View {
        let texts = page.links.saved(pr).ownTexts
        ScrollView {
            VStack(alignment: .leading, spacing: WritingLook.padding) {
                PartTitle(pr.text)
                // Nobody knows that before GitHub has answered.
                if page.list.lastPoll != nil {
                    Text(texts.isEmpty ? Self.isGone : "\(Self.isGone) Your text is kept.")
                        .foregroundStyle(SoftLook.second.color)
                }
                HStack(spacing: WritingLook.space) {
                    if !texts.isEmpty {
                        Button("Copy all") { page.links.copy(texts.joined(separator: "\n\n")) }
                    }
                    if let open = page.links.openOnGitHub {
                        Button("Open on GitHub") { open(pr) }
                    }
                    if !texts.isEmpty { Button("Delete") { asks = true } }
                }
                .buttonStyle(LookButtonStyle(style: QueueLook.style, small: true))
                ForEach(Array(texts.enumerated()), id: \.offset) { _, text in
                    Text(verbatim: text).textSelection(.enabled)
                        .padding(WritingLook.padding)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(WritingLook.card)
                }
            }
            .frame(maxWidth: 760, alignment: .leading)
            .padding(32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(QueueLook.font(.name))
        .foregroundStyle(SoftLook.text.color)
        .confirmationDialog("Delete what you wrote about \(pr.text)?", isPresented: $asks) {
            Button("Delete", role: .destructive) { page.links.type(pr) { $0.deleteOwnTexts() } }
        } message: {
            Text("You can\u{2019}t get it back. Nothing changes on GitHub.")
        }
    }
}
