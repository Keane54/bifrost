// The Proposals panel (docs/behaviour/reviews.md, "The Proposals panel"; PanelID.answer): what a
// request round has ready for the user on one PR of the My PRs tab, one card per comment, as the
// approved mockup lays it out. The flow (ProposalsFlow) gives the cards with their actions and
// runs the clicks, so the panel only lays out what each card gives it.
//
// - Review on the row or in its menu, or a click on a row with proposals or questions, opens the
//   panel for that PR. While it's open for that PR, a second open only brings it forward, and the
//   typed text, the open folds and any running click stay. A close drops them, and so does
//   Watch GitHub off, which closes the panel.
// - The intro counts the comments that need you, with Apply all from two cards that can apply.
//   When only the question about failed CI is left it keeps that question's own intro. The reason
//   of the last failed round shows under it.
// - Each card has its tag, its place with View on GitHub, the summary and the line, then the open
//   fold of what's proposed (the diff, the ticket's new text with what changed marked, or the
//   reply), the closed fold of the reviewer's comment, its buttons and the line of what Apply
//   does. A question card has a box for the answer. Once a click is on its way, or Apply went,
//   the card's state takes the place of its body. One that can't apply as it is keeps its body,
//   so the user still sees what Apply would send, with the reason in place of the after line.
// - The cards whose conversations were resolved on GitHub sit in a section under the others, with
//   Bring back and Clear. It starts closed unless they're all there is. One that goes quiet while
//   the panel is open stays where it is until the next open, so nothing jumps.
// - A large change shows "Show the change" with its counts in place of the diff until it's
//   clicked. In a shown change each file folds on a click, the files past what shows comfortably
//   start folded, and a very long line shows clipped with Show the full line (HeldDiff). None of
//   it changes what Apply pushes.
// - The store is observed, so the cards follow each change of a round or a poll, and the panel
//   reads the patch of each new held change as it comes.
// - All text from the session or GitHub shows as plain text, never as Markdown.
import AppKit
import BifrostFoundation
import BifrostLayout
import BifrostLook
import BifrostReviews
import BifrostSessions
import Observation
import SwiftUI

@MainActor
@Observable
package final class ProposalsPanels: PanelBodiesPart {
    // The intro when only the question about failed CI is left, and the line of a panel with
    // nothing to show.
    nonisolated package static let ciIntroText =
        "The failed checks on this PR require your input before Bifrost can continue."
    nonisolated package static let nothingText = "Nothing to review right now."

    // A fold of a card: what's proposed and a ticket edit's reply start open, the reviewer's
    // comment starts closed.
    package struct Fold: Hashable {
        package enum Kind: Hashable {
            case proposal, reply, comment
        }

        package var card: CardID
        package var kind: Kind
    }

    // The PR of the panel, or nil.
    package private(set) var pr: PRKey?
    // The flow of the open, or nil while Reviews doesn't run.
    package private(set) var flow: ProposalsFlow?
    // Why the last open of a link didn't work, until the user closes it.
    package private(set) var error: String?
    // The cards that were quiet when the panel opened, which the resolved section holds for as long
    // as they stay quiet.
    private var quietAtOpen: Set<CardID> = []
    // True once the user turned the resolved section from how it starts.
    private var turnedResolved = false
    // The folds the user turned from how they start.
    private var turned: Set<Fold> = []
    // What the user turned in the cards' diffs.
    package private(set) var diffFolds = DiffFolds()

    @ObservationIgnored package let links: ReviewsPanelLinks
    @ObservationIgnored private let opener: any AppOpener
    @ObservationIgnored private let look: PanelLook
    @ObservationIgnored private var host: NSView?
    // The last click or open of a link. A test waits for it.
    @ObservationIgnored package private(set) var task: Task<Void, Never>?
    // The read of the patches while the panel is open.
    @ObservationIgnored private var patchReads: Task<Void, Never>?
    // The word diff of each ticket edit's texts, so a redraw doesn't work it out again.
    @ObservationIgnored private var diffs: [DiffKey: [TextPiece]?] = [:]

    private struct DiffKey: Hashable {
        var old: String
        var new: String
    }

    package init(links: ReviewsPanelLinks, opener: any AppOpener, look: PanelLook) {
        self.links = links
        self.opener = opener
        self.look = look
    }

    var style: PanelStyle {
        PanelStyle(metrics: look.metrics, transparency: look.panelTransparency)
    }

    // Open the panel for the PR. While it's open for the PR, the open only brings it forward, and
    // the flow keeps the typed text and any click that runs.
    package func open(_ pr: PRKey) {
        if pr == self.pr, flow != nil {
            links.openPanel(.answer)
            return
        }
        drop()
        self.pr = pr
        flow = links.makeProposalsFlow(pr)
        if let flow { readPatches(flow) }
        quietAtOpen = Set(cards.filter(\.isQuiet).map(\.id))
        links.openPanel(.answer)
    }

    // MARK: - What the panel shows

    package var cards: [ProposalCard] { flow?.cards ?? [] }

    // The cards of the resolved section, and the others.
    package var resolvedCards: [ProposalCard] { cards.filter(isAside) }
    package var openCards: [ProposalCard] { cards.filter { !isAside($0) } }

    private func isAside(_ card: ProposalCard) -> Bool {
        card.isQuiet && quietAtOpen.contains(card.id)
    }

    package var showsResolved: Bool { openCards.isEmpty != turnedResolved }

    package func toggleResolved() { turnedResolved.toggle() }

    // The intro: how many comments need the user, or the CI question's own intro when only its
    // card or a held CI fix waits, or that there's nothing to do for an unused one. nil when every
    // card is done.
    package var intro: String? {
        let cards = cards
        if let intro = ProposalCards.intro(cards) { return intro }
        let open = cards.filter { $0.isCI && !$0.phase.isSettled }
        guard !open.isEmpty else { return nil }
        return open.allSatisfy(\.isUnusedFix) ? ProposalTexts.unusedFixIntro : Self.ciIntroText
    }

    package var showsApplyAll: Bool { flow?.showsApplyAll ?? false }

    package var applyAllText: String { ProposalTexts.applyAll(flow?.applyAllCount ?? 0) }

    // The footer line shows only while every card is a proposal.
    package var showsFooterLine: Bool {
        let cards = cards
        return !cards.isEmpty && ProposalCards.footerShows(cards)
    }

    // The diff of a change card's patch once it can show, or nil.
    package func diff(_ card: ProposalCard) -> HeldDiff? {
        guard case .change(let held)? = card.ask else { return nil }
        return flow?.diffs[held.commit]
    }

    // Where a change card's diff keeps what the user turned in it, or nil for any other card.
    package func place(_ card: ProposalCard) -> DiffFolds.Place? {
        guard case .change(let held)? = card.ask else { return nil }
        return DiffFolds.Place(card: card.id, commit: held.commit)
    }

    package func showChange(at place: DiffFolds.Place) {
        diffFolds.showFiles(at: place)
    }

    package func toggleFile(_ file: Int, at place: DiffFolds.Place) {
        diffFolds.toggle(file, at: place)
    }

    package func showFullLine(_ line: Int, of file: Int, at place: DiffFolds.Place) {
        diffFolds.showFull(line, of: file, at: place)
    }

    // A ticket edit's new text as a word diff of the text now, or nil when it's too long to
    // diff, so the card shows the new text plain.
    package func pieces(_ texts: TicketTexts) -> [TextPiece]? {
        let key = DiffKey(old: texts.current, new: texts.new)
        if let known = diffs[key] { return known }
        let made = TextDiff.pieces(texts.current, texts.new)
        diffs[key] = made
        return made
    }

    package func isOpen(_ kind: Fold.Kind, of card: CardID) -> Bool {
        let turned = turned.contains(Fold(card: card, kind: kind))
        return kind == .comment || quietAtOpen.contains(card) ? turned : !turned
    }

    package func toggle(_ kind: Fold.Kind, of card: CardID) {
        let fold = Fold(card: card, kind: kind)
        if turned.contains(fold) {
            turned.remove(fold)
        } else {
            turned.insert(fold)
        }
    }

    // The label of a card's button, or nil for a pick, whose buttons are the options. Apply on a
    // held CI fix pushes it with no thread to resolve, and on a ticket that may have been written
    // already it only replies, so they say so.
    nonisolated package static func label(_ action: CardAction, on card: ProposalCard)
        -> String?
    {
        switch action {
        case .apply:
            card.isCI
                ? ProposalTexts.applyAndPush
                : card.onlyReplies ? ProposalTexts.replyAndResolve : ProposalTexts.applyAndResolve
        case .askForChanges: ProposalTexts.askForChanges
        case .redo: card.canReadAgain ? ProposalTexts.tryAgain : ProposalTexts.redoIt
        case .somethingElse: ProposalTexts.somethingElse
        case .send: ProposalTexts.send
        case .tryAgain: ProposalTexts.tryAgain
        case .handleMyself:
            [.choice, .question, .ci].contains(card.tag)
                ? ProposalTexts.handleIt : ProposalTexts.discard
        case .bringBack: ProposalTexts.bringBack
        case .clear: ProposalTexts.clear
        case .pick: nil
        }
    }

    // MARK: - The clicks

    // Apply takes the card as the panel showed it, or as it is at the click, so a card whose
    // proposal goes before the Apply starts can still say so.
    package func apply(_ id: CardID, shown: ProposalCard? = nil) {
        let shown = shown ?? flow?.card(id)
        run { await $0.apply(id, shown: shown) }
    }
    package func applyAll() { run { await $0.applyAll() } }
    package func send(_ id: CardID) { run { await $0.send(id) } }
    package func pick(_ id: CardID, index: Int) { run { await $0.pick(id, index: index) } }
    package func redo(_ id: CardID) { run { await $0.redo(id) } }
    package func tryAgain(_ id: CardID) { run { await $0.tryAgain(id) } }
    package func handleMyself(_ id: CardID) { run { await $0.handleMyself(id) } }
    package func bringBack(_ id: CardID) { run { await $0.bringBack(id) } }
    package func askForChanges(_ id: CardID) { flow?.askForChanges(id) }
    package func somethingElse(_ id: CardID) { flow?.somethingElse(id) }
    package func cancel(_ id: CardID) { flow?.cancel(id) }

    // Close: the panel closes, and a click that runs goes on to its end.
    package func close() {
        links.closePanel(.answer)
    }

    // View on GitHub: the comment in the browser, only at its https address on github.com.
    package func openComment(_ card: ProposalCard) {
        guard let url = card.url, url.scheme == "https",
            url.host(percentEncoded: false)?.lowercased() == "github.com"
        else { return }
        let opener = opener
        task = Task { [weak self] in
            do throws(ActionRefusal) {
                try await opener.openInBrowser(url)
            } catch {
                self?.error = error.message
            }
        }
    }

    package func closeError() {
        error = nil
    }

    // The text of a card's box.
    func draft(_ id: CardID) -> Binding<String> {
        Binding(
            get: { [weak self] in self?.flow?.draft(id) ?? "" },
            set: { [weak self] in self?.flow?.setDraft(id, $0) })
    }

    private func run(_ click: @escaping @MainActor (ProposalsFlow) async -> Void) {
        guard let flow else { return }
        task = Task { await click(flow) }
    }

    // Read the patch of each change card's held commit at the open and after each change of the
    // cards, so a rework round's new commit shows once it comes. One that git couldn't hand over is
    // read again every few seconds while the panel is open.
    private func readPatches(_ flow: ProposalsFlow) {
        let changes = Observations { _ = flow.cards }
        patchReads = Task {
            for await _ in changes {
                await flow.loadPatches()
                while flow.hasUnreadPatch {
                    guard (try? await Task.sleep(for: .seconds(5))) != nil else { return }
                    await flow.loadPatches()
                }
            }
        }
    }

    // The flow and everything of the open go. A click that runs goes on to its end, and its
    // result doesn't show.
    private func drop() {
        patchReads?.cancel()
        patchReads = nil
        pr = nil
        flow = nil
        error = nil
        turned = []
        quietAtOpen = []
        turnedResolved = false
        diffFolds = DiffFolds()
        diffs = [:]
    }

    // Reviews stopped: the panel closes, since the flow holds the closed store.
    package func reviewsStopped() {
        let open = pr != nil || host != nil
        drop()
        if open { links.closePanel(.answer) }
    }

    // MARK: - PanelBodiesPart

    package func body(for panel: PanelID) -> NSView? {
        guard panel == .answer else { return nil }
        if let host { return host }
        let host = NSHostingView(rootView: ProposalsPanel(panels: self))
        host.sizingOptions = []
        self.host = host
        return host
    }

    // The PR of the panel after its title.
    package func titleSuffix(for panel: PanelID) -> String? {
        guard panel == .answer, let pr else { return nil }
        return "\(pr.repo) #\(pr.number)"
    }

    package func releaseBody(for panel: PanelID) {
        guard panel == .answer else { return }
        host = nil
        drop()
    }
}

// MARK: - The views

// The body of the Proposals panel: the intro, the cards and the footer.
struct ProposalsPanel: View {
    let panels: ProposalsPanels

    var body: some View {
        let style = panels.style
        let cards = panels.cards
        VStack(alignment: .leading, spacing: 0) {
            if cards.isEmpty {
                Text(ProposalsPanels.nothingText)
                    .foregroundStyle(style.dim)
                    .padding(.horizontal, style.points(16))
                    .padding(.vertical, style.points(12))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: style.points(12)) {
                        intro(style)
                        ForEach(panels.openCards) { card in
                            ProposalCardView(panels: panels, card: card, style: style)
                        }
                        resolved(style)
                    }
                    .padding(.horizontal, style.points(16))
                    .padding(.vertical, style.points(12))
                }
            }
            if let error = panels.error {
                ErrorLineView(text: error, metrics: style.metrics, link: whyLink(error)) {
                    panels.closeError()
                }
            }
            footer(style)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .font(style.font)
        .foregroundStyle(ThemeTokens.text.color)
    }

    private func whyLink(_ error: String) -> ErrorLink? {
        guard let pr = panels.pr, ErrorLink.namesLog(error) else { return nil }
        return .why { panels.links.showInLog(pr) }
    }

    // The intro with Apply all at its right, then the reason of the last failed round.
    @ViewBuilder
    private func intro(_ style: PanelStyle) -> some View {
        if panels.intro != nil || panels.showsApplyAll {
            HStack(alignment: .firstTextBaseline, spacing: style.points(10)) {
                if let intro = panels.intro {
                    Text(intro).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if panels.showsApplyAll {
                    Button(panels.applyAllText) { panels.applyAll() }
                        .buttonStyle(RowButtonStyle(tone: .tinted(.green), style: style))
                        .focusable(false)
                }
            }
        }
        if let reason = panels.flow?.lastError {
            Text(verbatim: reason)
                .foregroundStyle(style.dim)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // The section of the cards whose conversations were resolved on GitHub.
    @ViewBuilder
    private func resolved(_ style: PanelStyle) -> some View {
        let cards = panels.resolvedCards
        if !cards.isEmpty {
            FoldTitle(
                title: ProposalTexts.resolvedSection(cards.count), open: panels.showsResolved,
                style: style
            ) { panels.toggleResolved() }
            if panels.showsResolved {
                ForEach(cards) { card in
                    ProposalCardView(panels: panels, card: card, style: style)
                }
            }
        }
    }

    // The footer line while every card is a proposal, and Close.
    private func footer(_ style: PanelStyle) -> some View {
        HStack(spacing: style.points(8)) {
            if panels.showsFooterLine {
                Text(ProposalTexts.footer)
                    .foregroundStyle(style.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button(ProposalTexts.close) { panels.close() }
                .buttonStyle(RowButtonStyle(tone: .plain, style: style))
                .focusable(false)
        }
        .padding(.horizontal, style.points(16))
        .padding(.vertical, style.points(8))
        .overlay(alignment: .top) { EdgeLineView(metrics: style.metrics) }
    }

    // The colour of a card's tag: amber for a workflow change, green for code, the accent for a
    // ticket and violet for a choice, as the mockup has them, then blue for a reply, the text
    // colour for a question and red for failed CI.
    static func colour(_ tag: CardTag) -> Color {
        switch tag {
        case .workflow: RowTone.amber.colour
        case .code: RowTone.green.colour
        case .ticket: ThemeTokens.accent.color
        case .choice: ThemeTokens.choiceTag.color
        case .reply: RowTone.blue.colour
        case .question: ThemeTokens.text.color
        case .ci: RowTone.red.colour
        }
    }

    // A ticket edit's new text with what it puts in tinted green and what it takes out struck
    // through in red. A removed piece gets a space on a side where its neighbour has none, so it
    // doesn't run into the words around it. With no pieces it's the new text, plain.
    static func ticketText(_ pieces: [TextPiece]?, new: String) -> AttributedString {
        guard let pieces else { return AttributedString(new) }
        var text = AttributedString()
        for (index, piece) in pieces.enumerated() {
            var part = AttributedString(piece.text)
            switch piece.mark {
            case .kept:
                break
            case .inserted:
                part.foregroundColor = ThemeTokens.textInsert.color
                part.backgroundColor = ThemeTokens.textInsertTint.color
            case .removed:
                part.foregroundColor = ThemeTokens.diffRemove.color
                part.strikethroughStyle = Text.LineStyle.single
                if let before = pieces[..<index].last?.text.last, !before.isWhitespace {
                    text += AttributedString(" ")
                }
                if let after = pieces.dropFirst(index + 1).first?.text.first,
                    after.isLetter || after.isNumber
                {
                    part += AttributedString(" ")
                }
            }
            text += part
        }
        return text
    }
}

// One card: the head, then its body or the state that stands for it.
private struct ProposalCardView: View {
    let panels: ProposalsPanels
    let card: ProposalCard
    let style: PanelStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            head
            if Self.compact(card.phase) {
                state
            } else {
                content
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.black.opacity(0.3))
        .overlay { Rectangle().strokeBorder(style.edge, lineWidth: style.points(1)) }
    }

    // The phases whose state takes the place of the body. A card that can't apply as it is
    // keeps its body, so what it would send stays in view.
    static func compact(_ phase: CardPhase) -> Bool {
        switch phase {
        case .applying, .done, .reworking, .working, .outOfDate, .gone, .lost: true
        case .ready, .noWorkflowScope, .blocked: false
        }
    }

    // The tag, the place and View on GitHub.
    private var head: some View {
        HStack(alignment: .firstTextBaseline, spacing: style.points(8)) {
            TagView(tag: card.tag, style: style)
            Text(verbatim: card.place)
                .foregroundStyle(style.dim)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if card.url != nil, !Self.compact(card.phase) {
                Button(ProposalTexts.viewOnGitHub) { panels.openComment(card) }
                    .buttonStyle(.plain)
                    .foregroundStyle(style.dim)
                    .underline()
                    .focusable(false)
            }
        }
        .padding(.horizontal, style.points(12))
        .padding(.vertical, style.points(8))
        .overlay(alignment: .bottom) { EdgeLineView(metrics: style.metrics) }
    }

    // What the card is doing, in its place: a loader while a click or a round runs, a tick once
    // Apply went, why it's out of date with Redo it, or that its proposal has gone.
    private var state: some View {
        HStack(alignment: .center, spacing: style.points(8)) {
            switch card.phase {
            case .applying, .reworking, .working:
                TurningIcon(turning: true, icon: ButtonIcon(icon: .loader, size: style.points(12)))
                phaseText(ThemeTokens.text.color)
            case .done:
                ButtonIcon(icon: .check, size: style.points(12))
                    .foregroundStyle(RowTone.green.colour)
                phaseText(RowTone.green.colour)
            case .outOfDate, .ready, .noWorkflowScope, .blocked, .gone, .lost:
                phaseText(RowTone.amber.colour)
                Spacer(minLength: 0)
                ActionButtons(panels: panels, card: card, style: style, split: false)
            }
        }
        .padding(.horizontal, style.points(12))
        .padding(.vertical, style.points(10))
    }

    private func phaseText(_ colour: Color) -> some View {
        Text(card.phase.text ?? "")
            .foregroundStyle(colour)
            .fixedSize(horizontal: false, vertical: true)
    }

    // The summary, the line, the choices, the folds, the boxes and the buttons.
    private var content: some View {
        VStack(alignment: .leading, spacing: style.points(6)) {
            Text(verbatim: card.summary)
                .foregroundStyle(ThemeTokens.textStrong.color)
                .fixedSize(horizontal: false, vertical: true)
            if let line = card.line {
                Text(verbatim: line).fixedSize(horizontal: false, vertical: true)
            }
            if let checks = card.agentChecks {
                HStack(spacing: style.points(6)) {
                    Text(ProposalTexts.agentChecks).foregroundStyle(style.dim)
                    Text(checks.text).foregroundStyle(checks.tone.colour)
                }
                .accessibilityElement(children: .combine)
                .tip(checks.tip)
            }
            if let leftOut = card.leftOut {
                Text(verbatim: leftOut).fixedSize(horizontal: false, vertical: true)
            }
            if let note = card.note {
                Text(verbatim: note)
                    .foregroundStyle(card.isQuiet ? style.dim : RowTone.amber.colour)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if case .choices(let choices)? = card.ask {
                ChoicesView(panels: panels, card: card, choices: choices, style: style)
            }
            ProposalFolds(panels: panels, card: card, style: style)
            // A quiet question takes no answer, so its box only stays for text that's in it.
            // A failure that no hint changes has none either.
            if card.tag == .question || card.tag == .ci, card.step == nil,
                !card.isQuiet || panels.flow?.draft(card.id).isEmpty == false
            {
                ReviewTextArea(
                    text: panels.draft(card.id), placeholder: card.placeholder, lines: 3,
                    style: style
                )
                .disabled(!card.actions.contains(.send) && !card.isQuiet)
            }
            actions
            if panels.flow?.asking.contains(card.id) == true {
                AskBox(panels: panels, card: card, style: style)
            }
        }
        .padding(.horizontal, style.points(12))
        .padding(.top, style.points(10))
        .padding(.bottom, style.points(10))
    }

    // The buttons, then the reason Apply can't go now in amber, or what Apply or a pick does.
    private var actions: some View {
        VStack(alignment: .leading, spacing: style.points(4)) {
            HStack(spacing: style.points(8)) {
                ActionButtons(panels: panels, card: card, style: style)
            }
            if let reason = card.phase.text {
                Text(reason)
                    .foregroundStyle(RowTone.amber.colour)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let after = card.after, !card.isQuiet {
                Text(after)
                    .foregroundStyle(style.dim)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// The buttons of a card's actions, in the card's order, with Discard or I'll handle it apart at
// the right unless the row already pushes them there (split false). A pick's buttons are the
// options (ChoicesView), and Send of a question card sends its box.
private struct ActionButtons: View {
    let panels: ProposalsPanels
    let card: ProposalCard
    let style: PanelStyle
    var split = true

    var body: some View {
        let actions = card.actions
        ForEach(actions.filter { $0 != .handleMyself && $0 != .pick }, id: \.self) { action in
            if let label = ProposalsPanels.label(action, on: card) {
                Button(label) { click(action) }
                    .buttonStyle(RowButtonStyle(tone: tone(action), style: style))
                    .disabled(action == .send && blank)
                    .focusable(false)
            }
        }
        if actions.contains(.handleMyself) {
            if split { Spacer(minLength: 0) }
            QuietButton(
                label: ProposalsPanels.label(.handleMyself, on: card) ?? "", style: style
            ) {
                panels.handleMyself(card.id)
            }
        }
    }

    private var blank: Bool {
        (panels.flow?.draft(card.id) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
    }

    private func tone(_ action: CardAction) -> RowButtonStyle.Tone {
        action == .apply || action == .send ? .tinted(.green) : .plain
    }

    private func click(_ action: CardAction) {
        switch action {
        case .apply: panels.apply(card.id, shown: card)
        case .askForChanges: panels.askForChanges(card.id)
        case .redo: panels.redo(card.id)
        case .somethingElse: panels.somethingElse(card.id)
        case .send: panels.send(card.id)
        case .tryAgain: panels.tryAgain(card.id)
        case .handleMyself, .clear: panels.handleMyself(card.id)
        case .bringBack: panels.bringBack(card.id)
        case .pick: break
        }
    }
}

// The options of a choice card, one button each, with "Suggested" on the one the session
// suggests. They take a click only while the card offers a pick.
private struct ChoicesView: View {
    let panels: ProposalsPanels
    let card: ProposalCard
    let choices: [Choice]
    let style: PanelStyle

    var body: some View {
        let picks = card.actions.contains(.pick)
        VStack(alignment: .leading, spacing: style.points(6)) {
            ForEach(choices.indices, id: \.self) { index in
                Button {
                    panels.pick(card.id, index: index)
                } label: {
                    VStack(alignment: .leading, spacing: style.points(2)) {
                        HStack(spacing: style.points(6)) {
                            Text(verbatim: choices[index].label)
                            if choices[index].suggested {
                                Text(ProposalTexts.suggested)
                                    .font(style.font(11))
                                    .foregroundStyle(RowTone.green.colour)
                            }
                        }
                        if let detail = choices[index].detail {
                            Text(verbatim: detail).font(style.font(11))
                                .foregroundStyle(style.dim)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .buttonStyle(RowButtonStyle(tone: .plain, style: style))
                .disabled(!picks)
                .focusable(false)
            }
        }
    }
}

// The box of Ask for changes or Something else, with Cancel and Send under it. Send goes once
// the box has text and while the card still takes it.
private struct AskBox: View {
    let panels: ProposalsPanels
    let card: ProposalCard
    let style: PanelStyle

    private var sends: Bool {
        let text = (panels.flow?.draft(card.id) ?? "")
        return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (card.actions.contains(.askForChanges) || card.actions.contains(.somethingElse))
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: style.points(6)) {
            ReviewTextArea(
                text: panels.draft(card.id), placeholder: card.placeholder, lines: 3, style: style)
            HStack(spacing: style.points(8)) {
                Spacer(minLength: 0)
                Button(ProposalTexts.cancel) { panels.cancel(card.id) }
                    .buttonStyle(RowButtonStyle(tone: .plain, style: style))
                    .focusable(false)
                Button(ProposalTexts.send) { panels.send(card.id) }
                    .buttonStyle(RowButtonStyle(tone: .tinted(.green), style: style))
                    .disabled(!sends)
                    .focusable(false)
            }
        }
    }
}

// The title of a fold with its chevron, which a click turns.
private struct FoldTitle: View {
    let title: String
    let open: Bool
    let style: PanelStyle
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: style.points(4)) {
                ButtonIcon(icon: .chevronRight, size: style.points(10))
                    .rotationEffect(.degrees(open ? 90 : 0))
                Text(title)
                Spacer(minLength: 0)
            }
            .padding(.vertical, style.points(3))
        }
        .buttonStyle(IconButtonStyle(style: style, fills: true))
        .focusable(false)
    }
}

// The folds of a card: what's proposed, open at the start (the diff, the ticket's new text and
// its reply, or the reply), then the reviewer's comment, closed at the start.
private struct ProposalFolds: View {
    let panels: ProposalsPanels
    let card: ProposalCard
    let style: PanelStyle

    var body: some View {
        switch card.ask {
        case .change(let held)?:
            if let title = card.fold, let diff = panels.diff(card), let place = panels.place(card) {
                let turns = panels.diffFolds.turns(at: place)
                fold(title, .proposal) {
                    if turns.showsFiles(diff) {
                        DiffView(
                            diff: diff, place: place, turns: turns, panels: panels,
                            metrics: style.metrics
                        )
                        .equatable()
                    } else {
                        Button(ProposalTexts.showChange(held.stat)) {
                            panels.showChange(at: place)
                        }
                        .buttonStyle(RowButtonStyle(tone: .plain, style: style))
                        .focusable(false)
                    }
                }
            }
        case .ticket(let edit)?:
            if let title = card.fold, let texts = edit.texts {
                fold(title, .proposal) {
                    box(
                        Text(ProposalsPanel.ticketText(panels.pieces(texts), new: texts.new)))
                }
            }
            fold(ProposalTexts.replyFold, .reply) { box(Text(verbatim: edit.reply)) }
        case .reply(let reply)?:
            fold(card.fold ?? ProposalTexts.replyFold, .proposal) { box(Text(verbatim: reply)) }
        case .question?, .choices?, nil:
            EmptyView()
        }
        if let title = card.commentFold, let quote = card.quote {
            fold(title, .comment) {
                Text(verbatim: quote)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, style.points(10))
                    .padding(.vertical, style.points(4))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(alignment: .leading) {
                        Rectangle().fill(style.edge).frame(width: style.points(2))
                    }
            }
        }
    }

    // A fold: its title with the chevron, then its content while it's open.
    private func fold(
        _ title: String, _ kind: ProposalsPanels.Fold.Kind,
        @ViewBuilder content: () -> some View
    ) -> some View {
        let open = panels.isOpen(kind, of: card.id)
        return VStack(alignment: .leading, spacing: style.points(2)) {
            FoldTitle(title: title, open: open, style: style) { panels.toggle(kind, of: card.id) }
            if open { content() }
        }
    }

    // A text in a box, as the ticket's new text and a reply show.
    private func box(_ text: Text) -> some View {
        text
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, style.points(10))
            .padding(.vertical, style.points(8))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.black.opacity(0.4))
            .overlay { Rectangle().strokeBorder(style.edge, lineWidth: style.points(1)) }
    }
}

// The diff of a held change: each file in its own view (DiffFileView). It's equal while its diff,
// what the user turned in this card's diff and the scale are, so a store write for any PR or a
// click in another card doesn't lay it out again.
struct DiffView: View, Equatable {
    let diff: HeldDiff
    let place: DiffFolds.Place
    let turns: DiffFolds.Turns
    let panels: ProposalsPanels
    let metrics: CanvasMetrics

    nonisolated static func == (left: DiffView, right: DiffView) -> Bool {
        left.diff == right.diff && left.place == right.place && left.turns == right.turns
            && left.metrics == right.metrics
    }

    private var style: PanelStyle { PanelStyle(metrics: metrics, transparency: 0) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(diff.files.indices, id: \.self) { index in
                DiffFileView(
                    file: diff.files[index], index: index, open: turns.isOpen(index, of: diff),
                    full: turns.fullLines(index), place: place, panels: panels, metrics: metrics
                )
                .equatable()
            }
        }
        .background(Color.black.opacity(0.4))
        .overlay { Rectangle().strokeBorder(style.edge, lineWidth: style.points(1)) }
    }
}

// One file of a held change's diff: its line with the chevron and its path, which fold and open
// it, with Show at its right while it's folded, then its rows while it's open, added lines in
// green, removed lines in red and the rest in the context colour. A binary file shows git's lines
// for it. The rows sit in a lazy stack, so only those in view get laid out, and a line shown in
// full is a row for each piece of it (HeldDiffFile.rows). A clipped line has Show the full line at
// its right. It's equal while its file, its fold, its full lines and the scale are, so a click in
// another file doesn't lay it out again.
struct DiffFileView: View, Equatable {
    let file: HeldDiffFile
    let index: Int
    let open: Bool
    let full: Set<Int>
    let place: DiffFolds.Place
    let panels: ProposalsPanels
    let metrics: CanvasMetrics

    nonisolated static func == (left: DiffFileView, right: DiffFileView) -> Bool {
        left.file == right.file && left.index == right.index && left.open == right.open
            && left.full == right.full && left.place == right.place
            && left.metrics == right.metrics
    }

    private var style: PanelStyle { PanelStyle(metrics: metrics, transparency: 0) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            head
            if open {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(file.rows(full: full)) { row in
                        self.row(row)
                    }
                }
                .padding(.vertical, style.points(6))
            }
        }
    }

    private var head: some View {
        HStack(spacing: style.points(8)) {
            Button {
                panels.toggleFile(index, at: place)
            } label: {
                HStack(spacing: style.points(4)) {
                    ButtonIcon(icon: .chevronRight, size: style.points(10))
                        .rotationEffect(.degrees(open ? 90 : 0))
                    Text(verbatim: file.path)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
            }
            .buttonStyle(IconButtonStyle(style: style, fills: true))
            .focusable(false)
            if !open {
                link(ProposalTexts.showFile) { panels.toggleFile(index, at: place) }
            }
        }
        .padding(.horizontal, style.points(10))
        .padding(.vertical, style.points(4))
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { EdgeLineView(metrics: style.metrics) }
    }

    // A line or a piece of one. A line that doesn't fit and isn't shown in full shows its first
    // piece with Show the full line at its right.
    private func row(_ row: HeldDiffRow) -> some View {
        let line = file.lines[row.line]
        let clipped = line.pieces > 1 && !full.contains(row.line)
        return HStack(alignment: .firstTextBaseline, spacing: style.points(8)) {
            Text(verbatim: line.piece(row.piece))
                .foregroundStyle(colour(line.kind))
                .fixedSize(horizontal: false, vertical: true)
            if clipped {
                Spacer(minLength: 0)
                link(ProposalTexts.showFullLine) {
                    panels.showFullLine(row.line, of: index, at: place)
                }
            }
        }
        .padding(.horizontal, style.points(10))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint(line.kind))
    }

    // A dim, underlined text that takes a click, as View on GitHub is.
    private func link(_ label: String, action: @escaping @MainActor () -> Void) -> some View {
        Button(label, action: action)
            .buttonStyle(.plain)
            .foregroundStyle(style.dim)
            .underline()
            .fixedSize()
            .focusable(false)
    }

    private func colour(_ kind: HeldDiffLine.Kind) -> Color {
        switch kind {
        case .add: ThemeTokens.diffAdd.color
        case .remove: ThemeTokens.diffRemove.color
        case .context: ThemeTokens.diffContext.color
        }
    }

    private func tint(_ kind: HeldDiffLine.Kind) -> Color {
        switch kind {
        case .add: ThemeTokens.diffAddTint.color
        case .remove: ThemeTokens.diffRemoveTint.color
        case .context: .clear
        }
    }
}

// The tag of a card: its text and its border in its colour.
private struct TagView: View {
    let tag: CardTag
    let style: PanelStyle

    var body: some View {
        let colour = ProposalsPanel.colour(tag)
        Text(tag.text)
            .font(style.font(11))
            .foregroundStyle(colour)
            .padding(.horizontal, style.points(6))
            .overlay { Rectangle().strokeBorder(colour, lineWidth: style.points(1)) }
            .fixedSize()
    }
}

// A button with no border in the dim text colour, as I'll handle it is in the mockup.
private struct QuietButton: View {
    let label: String
    let style: PanelStyle
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, style.points(4))
                .frame(minHeight: style.points(16))
        }
        .buttonStyle(IconButtonStyle(style: style))
        .focusable(false)
    }
}
