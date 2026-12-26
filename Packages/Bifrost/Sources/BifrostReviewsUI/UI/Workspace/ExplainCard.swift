// The card of Explain in the code, and what the page does with it (docs/behaviour/review-window.md,
// "Explain"). Its sizes and colours are WritingLook's.
// The code can be a stranger's, so what the agent says about it is only ever drawn as text: no
// links and no pictures.
import AppKit
import BifrostFoundation
import BifrostLook
import BifrostReviews
import SwiftUI

extension ReviewPage {
    private var explain: ExplainModel? { links.explain }

    // Without it there's no button, no key and no menu item that acts.
    var canExplain: Bool { explain?.isOffered ?? false }

    // E, or a menu of the selection.
    func explainLines() {
        guard canExplain, let explain, let pr else { return }
        // Out of sight, the first press only shows where you are, as with a comment.
        guard let place = writing.current else { return files.goToCaret() }
        guard let diff = files.file(place.path)?.diff, let seen = lines(of: place.path) else {
            return
        }
        explain.explain(writing.plain(place), in: diff, seen: seen, repo: pr.repo)
        writing.moved()
        files.bringUp(place)
    }

    // Cmd+Return, the Share of the question. What you can't see isn't sent, so then it only brings
    // the card up. False when nothing's asked.
    func sendExplain(in code: CodeView?) -> Bool {
        guard showsFiles, let explain, let card = explain.card, card.state == .asking,
            let place = explainCards.first, let file = files.file(place.path)
        else { return false }
        if file.folded {
            files.fold(place.path)
            files.go(to: place.path)
        } else if code?.showsStart(ofCard: place.id) == true {
            explain.send()
        } else {
            code?.bringUp(card: place.id)
        }
        return true
    }

    func closeExplain() {
        explain?.close()
        writing.moved()
    }

    // It's under the last of its lines while those are surely still the ones on the screen, and
    // otherwise under the file's header. The card says which lines it's about.
    var explainCards: [CardPlace] {
        guard let card = explain?.card, let now = lines(of: card.place.path) else { return [] }
        let isSame =
            card.seen == now
            || card.place.side == .right && card.seen.bases.head == now.bases.head
        let place = card.place
        return [
            CardPlace(
                id: WritingCardID.explain(card.id).text, path: place.path,
                under: isSame
                    ? LinePlace(path: place.path, side: place.side, line: place.line) : nil)
        ]
    }

    // The lines it's about, while it's under them.
    var explainedPlace: FindingPlace? {
        explainCards.first?.under == nil ? nil : explain?.card?.place
    }

    // The menu of the selection would be over the card.
    func isExplained(_ place: FindingPlace) -> Bool { explainedPlace == place }

    private func lines(of path: String) -> ExplainModel.Seen? {
        guard files.changes == .shown, let comparison = files.comparison else { return nil }
        return ExplainModel.Seen(
            bases: comparison.bases, scope: comparison.scope,
            isSinceViewed: files.sinceViewed.contains(path))
    }
}

struct ExplainCard: View {
    let id: UUID
    let page: ReviewPage

    var body: some View {
        if let explain = page.links.explain, let card = explain.card, card.id == id {
            VStack(alignment: .leading, spacing: WritingLook.space) {
                HStack(alignment: .firstTextBaseline, spacing: WritingLook.space) {
                    Text(verbatim: WritingText.place(card.place))
                        .font(WritingLook.text(.name, .semibold)).lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    PrivateMark(text: "Not posted to GitHub")
                }
                if page.explainCards.first?.under == nil {
                    SmallText("These lines may have moved.")
                }
                if case .answer(let text) = card.state {
                    Prose(text, label: "Explanation", most: WritingLook.mostText)
                } else {
                    Prose(card.words)
                }
                HStack(spacing: 7) {
                    acts(card, explain)
                    Button("Close") { page.closeExplain() }.help("Close (Esc)")
                }
                .padding(.top, 2)
                // The question is about this text, so it's there without a click.
                if let request = card.request, card.showsText || card.state == .asking {
                    ExactText(text: request.text, label: "What\u{2019}s shared")
                }
            }
        }
    }

    @ViewBuilder
    private func acts(_ card: ExplainModel.Card, _ explain: ExplainModel) -> some View {
        switch card.state {
        case .asking:
            Button("Share") { explain.send() }
                .buttonStyle(WritingLook.mainButton)
                .help("Share this with \(AIProvider.current.program) (\u{2318}\u{21a9})")
            Toggle(
                "Always in this repository",
                isOn: Binding(get: { card.always }, set: { explain.tick(always: $0) })
            )
            .padding(.horizontal, 5)
        case .explaining: Button("Stop") { explain.stop() }
        case .answer(let text): Button("Copy") { page.links.copy(text) }
        case .stopped, .failed:
            if card.request != nil { Button("Try again") { explain.send() } }
        }
        if card.request != nil, card.state != .asking {
            Button(card.showsText ? "Hide what\u{2019}s shared" : "What\u{2019}s shared") {
                explain.showText(!card.showsText)
            }
        }
    }
}
