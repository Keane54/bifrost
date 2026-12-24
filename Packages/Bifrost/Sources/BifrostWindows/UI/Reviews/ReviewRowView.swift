// One row of the Reviews panel (docs/behaviour/reviews.md, "The panel"): the two lines of the
// design (layout B). The rules give each text, its colour and its tip (ReviewRow), so the row
// only lays them out.
//
// - Line 1: the dot of Claude's result, the repository, the PR number (a link to the PR on
//   GitHub), the title, then the team tag (For review) or the cross of the failed checks (My PRs).
// - Line 2 of For review: the notes (the author, the size and the age, or the line of Claude's
//   result), then at the right the state text with its tip ("Review failed" with the reason of a
//   failed round) and the buttons of the row (ReviewsMenu.buttons): Approve (green) while the row
//   offers it, Comment (amber) or Request changes (red) for Claude's draft, Remove for a row that
//   others approved, Review (Try again on a failed row) while a round can start, and Pause for a
//   new request. Review on a new request has the strong text colour. Approve makes the click of
//   the user in its action, and waits while CI runs. While a review write of the PR has a
//   progress (an approval, or a send of a review), the progress takes the place of the
//   state text and the buttons (WriteProgressLabel). That place keeps one width while the write
//   runs (ReviewRowActions), so nothing to its left moves (user decision, 2026-11-25).
// - Line 2 of My PRs: the review status with its square, the reviewers in the colours of their
//   opinions, the notes (later Copilot comments, older comments), then at the right the Claude
//   state with its tip and the row's buttons (ReviewsMenu.buttons). A row that GitHub says can
//   merge now shows the Merge button in place of the Claude state (MergeButton). A row that needs
//   you has the red box of the Overview before its text, and the Review button of a row where
//   proposals wait is green, as it's the next step there.
// - Line 2 of Reviewed: the author and when you reviewed it, then the amber note of the commits
//   that landed since, with its tip, and your verdict at the right with its tip. Closed has Merged
//   or Closed with its square first, as My PRs has the review status. On both, an x at the end of
//   line 1 clears the row while the pointer is on it.
// - Line 2 has its two parts side by side while both fit in full. In a narrower panel, such as the
//   300-unit column of the Fixed layout, the right part gets a line of its own, and only its text
//   shortens there (lineTwo).
// - A new request flashes while the Row flash setting is on: a red layer behind the row whose
//   opacity goes from 1 to 0.25 and back in 1 s, as the brackets of the red box of the Overview.
//   The red box of a My PRs row flashes the same way. With Reduce Motion on, both stay still.
// - A plain click and a double-click on the row go to the model. The host gives Cmd+click and the
//   menu, and a Cmd+click on the x still only clears. No part of the row takes the focus.
import BifrostFoundation
import BifrostLook
import BifrostReviews
import SwiftUI

struct ReviewRowView: View {
    let model: ReviewsPanelModel
    let row: ReviewRow
    // The first row of the list has no line above it.
    let first: Bool
    let rowFlash: Bool
    // The look of the panel: the sizes at the Interface scale, the fonts and the press tint.
    let style: PanelStyle
    // The frames of the x of the rows, which the host reads for a Cmd+click (ReviewsHost).
    let clears: ItemFrames<PRKey>
    // True while the pointer is on the row, which shows the x of a Reviewed or Closed row.
    @State private var hovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: style.points(2)) {
            lineOne
            switch row.tab {
            case .toReview: toReviewLine
            case .mine: myPRLine
            case .reviewed, .closed: keptLine
            }
        }
        .padding(.horizontal, style.points(6))
        .padding(.vertical, style.points(4))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            if row.flash && rowFlash {
                Flashing { Rectangle().fill(ThemeTokens.boxRed.opacity(0.35).color) }
            }
        }
        .overlay(alignment: .top) {
            if !first { EdgeLineView(metrics: style.metrics) }
        }
        .contentShape(Rectangle())
        // A click waits to see that it isn't a double-click. What it opens can cover the row, and
        // the second click would then land on that.
        .gesture(
            TapGesture(count: 2).onEnded { model.doubleClick(row.id) }
                .exclusively(before: TapGesture().onEnded { model.click(row.id, command: false) })
        )
        .onHover { hovered = $0 }
        .accessibilityElement(children: .contain)
    }

    // MARK: - Line 1

    private var lineOne: some View {
        HStack(alignment: .center, spacing: style.points(6)) {
            if let dot = row.dot {
                Rectangle().fill(dot.colour)
                    .frame(width: style.points(6), height: style.points(6))
                    .accessibilityHidden(true)
            }
            Text(row.repo).lineLimit(1).fixedSize()
            PRNumberLink(number: row.id.number) {
                model.choose(.openOnGitHub, for: row.id)
            }
            Text(row.title)
                .foregroundStyle(ThemeTokens.textStrong.color)
                .lineLimit(1)
                .truncationMode(.tail)
            if let tag = row.tag { tagView(tag) }
            Spacer(minLength: 0)
            if row.tab == .reviewed || row.tab == .closed { clearButton }
        }
    }

    // The x of a Reviewed or Closed row, which clears it. Its place is kept while the pointer is
    // away, so line 1 never moves, but then it shows nothing and takes no click. Its frame goes to
    // the host, which takes every Cmd+click on a row, so a Cmd+click here clears too.
    private var clearButton: some View {
        let (clears, id) = (clears, row.id)
        return ClearRowButton(style: style, tip: model.tip(.clear, row)) {
            model.choose(.clear, for: id)
        }
        .opacity(hovered ? 1 : 0)
        .allowsHitTesting(hovered)
        .accessibilityHidden(!hovered)
        .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .named(ReviewsPanel.rowSpace))
        } action: {
            clears.items[id] = $0
        }
        .onAppear { clears.itemAppeared(id) }
        .onDisappear { clears.itemLeft(id) }
    }

    // The team tag of a For review row has a border. The mark of a My PRs row is the red cross of
    // failed checks, the green tick of passed CI or the amber loader of running CI, each with its
    // tip. From before a failed poll it's dim and keeps still. A Reviewed or Closed row has no tag.
    @ViewBuilder
    private func tagView(_ tag: RowLabel) -> some View {
        switch row.tab {
        case .toReview, .reviewed, .closed:
            Text(tag.text)
                .font(style.font(10))
                .foregroundStyle(tag.tone.colour)
                .padding(.horizontal, style.points(2))
                .overlay {
                    Rectangle().strokeBorder(
                        ThemeTokens.panelEdge.color, lineWidth: style.points(1))
                }
                .fixedSize()
        case .mine:
            let isOld = model.marksAreOld
            let colour = isOld ? ThemeTokens.textDim.color : tag.tone.colour
            if tag.loader {
                // The loader takes the slot of the cross and turns with the same rule as the
                // other loaders, so it keeps still with Reduce Motion on.
                TurningIcon(
                    turning: !isOld, icon: ButtonIcon(icon: .loader, size: style.points(10))
                )
                .foregroundStyle(colour)
                .fixedSize()
                .tip(model.markTip(row))
            } else {
                Text(tag.text)
                    .foregroundStyle(colour)
                    .fixedSize()
                    .tip(model.markTip(row))
            }
        }
    }

    // MARK: - Line 2

    // The two parts of line 2: side by side while both fit in full, else the right part on a line
    // of its own. The row picks by the width it keeps room for, so it doesn't change its height
    // while its text changes: room is the longest text the right part gets while work runs, and
    // the notes keep room for the longest age. The first line of the narrow form shortens its long
    // texts and leaves the short ones whole, and the second only its text, never a button.
    private func lineTwo(
        room: String? = nil, @ViewBuilder left: () -> some View,
        @ViewBuilder right: () -> some View
    ) -> some View {
        let left = HStack(alignment: .center, spacing: style.points(10)) { left() }
        let right = right()
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: style.points(10)) {
                left
                Spacer(minLength: 0)
                ZStack(alignment: .trailing) {
                    if let room { kept(room) }
                    right
                }
                .fixedSize()
            }
            VStack(alignment: .trailing, spacing: style.points(2)) {
                left.frame(maxWidth: .infinity, alignment: .leading)
                right
            }
        }
        .foregroundStyle(ThemeTokens.textDim.color)
    }

    // A hidden text that only holds its width.
    private func kept(_ text: String) -> some View {
        Text(text).lineLimit(1).hidden().accessibilityHidden(true)
    }

    private var toReviewLine: some View {
        lineTwo {
            notes
        } right: {
            ReviewRowActions(model: model, row: row, style: style)
        }
    }

    private var myPRLine: some View {
        lineTwo(room: RowText.claude(.resolvingConflicts).text) {
            if let review = row.review { squared(review) }
            if !row.reviewers.isEmpty {
                Text(reviewerNames).lineLimit(1).truncationMode(.tail)
            }
            ForEach(row.notes, id: \.self) { note in
                Text(note).lineLimit(1).tip(row.tip(ofNote: note))
            }
            if let checks = row.checks { amberNote(checks) }
        } right: {
            HStack(spacing: style.points(6)) {
                if case .mine(_, let claude) = row.state, claude.needsTheUser {
                    Flashing(on: rowFlash) {
                        Rectangle().strokeBorder(
                            ThemeTokens.boxRed.color, lineWidth: style.points(1))
                    }
                    .frame(width: style.points(10), height: style.points(10))
                    .accessibilityHidden(true)
                }
                if !row.status.text.isEmpty { label(row.status) }
                if case .mine(_, .readyToMerge(let offer)) = row.state {
                    MergeButton(model: model, pr: row.id, offer: offer, style: style)
                }
                ForEach(ReviewsMenu.buttons(row), id: \.self) { item in
                    Button(ReviewsMenu.buttonLabel(item, row)) {
                        model.choose(item, for: row.id)
                    }
                    .buttonStyle(
                        RowButtonStyle(tone: ReviewRowActions.tone(item, row), style: style))
                    .disabled(!model.isEnabled(item, row))
                    .focusable(false)
                }
            }
        }
    }

    // Line 2 of a Reviewed or Closed row: Merged or Closed with its square on a Closed row, the
    // notes, the amber note of the commits since your review on a Reviewed row, then your verdict
    // at the right.
    private var keptLine: some View {
        lineTwo {
            if let review = row.review { squared(review) }
            notes
            if let since = row.since { amberNote(since) }
        } right: {
            label(row.status)
        }
    }

    private func amberNote(_ note: RowLabel) -> some View {
        Text(note.text)
            .foregroundStyle(note.tone.colour)
            .lineLimit(1)
            .tip(note.tip)
    }

    // A label with the square of its colour before it: the review status of a My PRs row, or
    // Merged or Closed on a Closed row.
    private func squared(_ label: RowLabel) -> some View {
        HStack(spacing: style.points(6)) {
            Rectangle().fill(label.tone.colour)
                .frame(width: style.points(6), height: style.points(6))
                .accessibilityHidden(true)
            Text(label.text)
        }
        .foregroundStyle(label.tone.colour)
        .fixedSize()
        .tip(label.tip)
    }

    // The notes of a For review row: the author, the size and the age, or the line of Claude's
    // result. A Reviewed or Closed row has the same two kinds: the author, and when you reviewed it
    // or when it closed. An age at the end of the line keeps room for the longest one.
    private var notes: some View {
        ForEach(Array(row.notes.enumerated()), id: \.offset) { index, note in
            ZStack(alignment: .leading) {
                if index == row.notes.count - 1, row.since == nil {
                    kept(RowText.longestAge(in: note))
                }
                Text(Self.coloured(note)).lineLimit(1)
            }
        }
    }

    // A size has what's added in green and what's removed in red, as in the review window.
    static func coloured(_ note: String) -> AttributedString {
        guard let size = RowText.sizeParts(note) else { return AttributedString(note) }
        var added = AttributedString(size.added ?? "")
        added.foregroundColor = Look.added.color
        var removed = AttributedString(size.removed ?? "")
        removed.foregroundColor = Look.removed.color
        let space = size.added != nil && size.removed != nil ? " " : ""
        return added + AttributedString(space) + removed
    }

    // A text of the row in its colour, with its tip.
    private func label(_ label: RowLabel) -> some View {
        Text(label.text)
            .foregroundStyle(label.tone.colour)
            .lineLimit(1)
            .tip(label.tip)
    }

    // The reviewer names in the colours of their opinions, with dim commas between them.
    private var reviewerNames: AttributedString {
        var text = AttributedString()
        for (index, reviewer) in row.reviewers.enumerated() {
            if index > 0 {
                var comma = AttributedString(", ")
                comma.foregroundColor = ThemeTokens.textDim.color
                text += comma
            }
            var name = AttributedString(reviewer.name)
            name.foregroundColor = reviewer.tone.colour
            text += name
        }
        return text
    }

}

// The Merge button of a My PRs row (docs/behaviour/reviews.md, "Merging"): Merge in soft green
// and, when the repository allows more than one method, a small arrow beside it that opens the
// menu of the methods below it. Each makes the click of the user in its action, and both are off
// while a merge of the PR runs or waits for the poll that shows it.
private struct MergeButton: View {
    let model: ReviewsPanelModel
    let pr: PRKey
    let offer: MergeOffer
    let style: PanelStyle
    @State private var anchor = AnchorBox()

    var body: some View {
        HStack(spacing: style.points(2)) {
            Button(MergeTexts.button) { model.merge(pr, click: UserClick()) }
                .buttonStyle(RowButtonStyle(tone: .tinted(.green), style: style))
                .focusable(false)
            if offer.hasChoice {
                Button(action: showMenu) {
                    ButtonIcon(icon: .chevronDown, size: style.points(10))
                }
                .buttonStyle(RowButtonStyle(tone: .tinted(.green), style: style))
                .focusable(false)
                .background(ButtonAnchor(box: anchor))
            }
        }
        .disabled(!model.canMerge(pr))
    }

    private func showMenu() {
        guard let view = anchor.view, let window = view.window else { return }
        let rect = window.convertToScreen(view.convert(view.bounds, to: nil))
        model.showMergeMenu(pr, below: rect, in: window)
    }
}

// The place of the state text and the buttons of a For review row (user decision, 2026-11-25).
// While a review write of the PR has a progress, the progress shows there in place of them. The
// place keeps one width while the write runs, so nothing to its left moves when the progress starts
// or ends: hidden copies of the state text with the buttons and of the widest progress
// ("Requesting changes…") lie under the shown content, so the place is as wide as the wider of the
// two. A hidden copy keeps its size, but it shows nothing, takes no click and has no tip.
struct ReviewRowActions: View {
    // The progress with the widest text. Its hidden copy does not turn its loader.
    static let widest = ReviewWriteProgress.running(.requestChanges)

    let model: ReviewsPanelModel
    let row: ReviewRow
    let style: PanelStyle

    var body: some View {
        ZStack(alignment: .trailing) {
            Group {
                WriteProgressLabel(progress: Self.widest, style: style, turns: false)
                idle(row.status.text.isEmpty ? nil : row.status, live: false)
            }
            .hidden()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            if let progress = model.progress(row.id) {
                WriteProgressLabel(progress: progress, style: style)
            } else {
                idle(model.shownStatus(row), live: true)
            }
        }
    }

    // The state text and the buttons of the row. Only the live copy has the tips and the clicks.
    private func idle(_ status: RowLabel?, live: Bool) -> some View {
        HStack(spacing: style.points(6)) {
            if let status {
                Text(status.text)
                    .foregroundStyle(status.tone.colour)
                    .lineLimit(1)
                    .tip(live ? status.tip : nil)
            }
            ForEach(ReviewsMenu.buttons(row), id: \.self) { item in
                Button(item.label) {
                    if item == .approve {
                        model.approve(row.id, click: UserClick())
                    } else {
                        model.choose(item, for: row.id)
                    }
                }
                .buttonStyle(RowButtonStyle(tone: Self.tone(item, row), style: style))
                .disabled(!live || !model.isEnabled(item, row))
                .focusable(false)
                .tip(live ? model.tip(item, row) : nil)
            }
        }
    }

    // The tone of a button on either tab: each result of Claude has its colour, Remove is dim,
    // Review on a new request is strong, and Review on a My PRs row where proposals wait is green,
    // as it's the next step there.
    static func tone(_ item: ReviewsMenuItem, _ row: ReviewRow) -> RowButtonStyle.Tone {
        switch item {
        case .approve: .tinted(.green)
        case .comment: .tinted(.amber)
        case .requestChanges: .tinted(.red)
        case .remove: .dim
        case .review where row.state == .toReview(.newRequest): .strong
        case .answerClaude: .tinted(.green)
        default: .plain
        }
    }
}

extension RowTone {
    // The soft green of an approval (the colour svc-ok of the Electron app).
    static let approveGreen = TokenColour.rgb(0x86, 0xc4, 0x8f)

    // The colour of the tone in the look: green, the amber of a yellow box, the red of a red
    // box, the blue of the priority 3, the light cyan accent, the text colour and the dim text
    // colour.
    @MainActor var colour: Color {
        switch self {
        case .green: Self.approveGreen.color
        case .amber: ThemeTokens.boxYellow.color
        case .red: ThemeTokens.boxRed.color
        case .blue: ThemeTokens.priorities[2].color
        case .accent: ThemeTokens.accent.color
        case .plain: ThemeTokens.text.color
        case .dim: ThemeTokens.textDim.color
        }
    }
}

extension View {
    // The Bifrost tooltip of the view, or none for no text.
    @ViewBuilder
    func tip(_ text: String?) -> some View {
        if let text {
            background(TipAnchor(text: text, side: .top))
        } else {
            self
        }
    }
}

// The flash of the red box of the Overview: the opacity of the content goes from 1 to 0.25 and
// back in 1 s, ease in and out, with no end. With on false, or with Reduce Motion on, the content
// shows and does not flash. The flash takes no pointer input.
private struct Flashing<Content: View>: View {
    var on = true
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if on && !reduceMotion {
                content().phaseAnimator([1.0, 0.25]) { view, opacity in
                    view.opacity(opacity)
                } animation: { _ in
                    .easeInOut(duration: 0.5)
                }
            } else {
                content()
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// The progress of a review write in the place of the buttons of its row
// (RowText.progress): the lucide loader that turns one time each second, linear
// and with no end, with "Approving…", "Commenting…" or "Requesting changes…" in the text colour,
// then the lucide check with "Approved", "Commented" or "Changes requested" in the colour of the
// review. With Reduce Motion on, the loader does not turn. The label has the height and the side
// padding of a row button, so the row keeps its height. It is not a button: it takes no click.
// turns false keeps the loader still, for a hidden copy that only holds the width of the label.
struct WriteProgressLabel: View {
    // The time of one turn of the loader, in seconds.
    nonisolated static let turn: TimeInterval = 1

    let progress: ReviewWriteProgress
    let style: PanelStyle
    var turns = true

    var body: some View {
        let label = RowText.progress(progress)
        HStack(spacing: style.points(4)) {
            switch progress {
            case .running: loader
            case .confirmed: ButtonIcon(icon: .check, size: style.points(12))
            }
            Text(label.text)
        }
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, style.points(6))
        .frame(minHeight: style.points(16))
        .foregroundStyle(label.tone.colour)
    }

    // A turn ends at 360 degrees, which looks the same as the start, so the repeat has no jump.
    private var loader: some View {
        TurningIcon(turning: turns, icon: ButtonIcon(icon: .loader, size: style.points(12)))
    }
}

// An icon that turns one time each second, linear and with no end, while turning is true. With
// Reduce Motion on, or while turning is false, it does not turn. A turn ends at 360 degrees, which
// looks the same as the start, so the repeat has no jump.
struct TurningIcon: View {
    // The time of one turn, in seconds.
    nonisolated static var turn: TimeInterval { WriteProgressLabel.turn }

    // True when the icon turns: it is asked to, and Reduce Motion is off.
    nonisolated static func turns(_ turning: Bool, reduceMotion: Bool) -> Bool {
        turning && !reduceMotion
    }

    let turning: Bool
    let icon: ButtonIcon
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if Self.turns(turning, reduceMotion: reduceMotion) {
            icon.keyframeAnimator(initialValue: Angle.zero, repeating: true) { view, angle in
                view.rotationEffect(angle)
            } keyframes: { _ in
                LinearKeyframe(Angle.degrees(360), duration: WriteProgressLabel.turn)
            }
        } else {
            icon
        }
    }
}

// The x of a Reviewed or Closed row: the x icon of 12 in a button of 16, in the dim text colour and
// the text colour under the pointer, with its Bifrost tooltip. It never takes the focus.
private struct ClearRowButton: View {
    let style: PanelStyle
    let tip: String?
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            ButtonIcon(icon: .x, size: style.points(12))
                .frame(width: style.points(16), height: style.points(16))
        }
        .buttonStyle(PressTintStyle())
        .foregroundStyle((hovered ? ThemeTokens.text : ThemeTokens.textDim).color)
        .onHover { hovered = $0 }
        .focusable(false)
        .tip(tip)
    }
}

// The PR number of line 1: a link to the PR on GitHub in the dim text colour, with the text
// colour and an underline under the pointer.
private struct PRNumberLink: View {
    let number: Int
    let open: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: open) {
            // Verbatim, so SwiftUI doesn't localize the number into "#2,027".
            Text(verbatim: RowText.number(number))
                .underline(hovered)
                .foregroundStyle((hovered ? ThemeTokens.text : ThemeTokens.textDim).color)
                .lineLimit(1)
                .fixedSize()
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(.timingCurve(0.4, 0, 0.2, 1, duration: 0.15), value: hovered)
        .onHover { hovered = $0 }
        .pointerStyle(.link)
        .focusable(false)
        .accessibilityLabel("Open PR #\(number) on GitHub")
    }
}

// A small button of the panel: a border, a dark fill, the strong text colour under the pointer
// and the press tint of the panel during a press. dim gives the dim text colour (Remove), strong
// the strong text colour (Review on a new request), and tinted the colour of a result of Claude
// for the text and the border (Approve, Comment, Request changes, and the green Review of a My PRs
// row where proposals wait). A disabled button is faint.
struct RowButtonStyle: ButtonStyle {
    enum Tone {
        case plain, dim, strong
        case tinted(RowTone)
    }

    let tone: Tone
    let style: PanelStyle

    func makeBody(configuration: Configuration) -> some View {
        RowButton(configuration: configuration, tone: tone, style: style)
    }

    private struct RowButton: View {
        let configuration: Configuration
        let tone: Tone
        let style: PanelStyle
        @Environment(\.isEnabled) private var enabled
        @State private var hovered = false

        var body: some View {
            configuration.label
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, style.points(6))
                .frame(minHeight: style.points(16))
                .foregroundStyle(colour)
                .background(
                    configuration.isPressed && enabled ? style.press : Color.black.opacity(0.35))
                .overlay {
                    Rectangle().strokeBorder(edge, lineWidth: style.points(1))
                }
                .opacity(enabled ? 1 : 0.4)
                .contentShape(Rectangle())
                .onHover { hovered = $0 }
                .animation(.easeInOut(duration: 0.15), value: hovered)
        }

        private var colour: Color {
            if hovered && enabled { return ThemeTokens.textStrong.color }
            switch tone {
            case .plain: return ThemeTokens.text.color
            case .dim: return ThemeTokens.textDim.color
            case .strong: return ThemeTokens.textStrong.color
            case .tinted(let tint): return tint.colour
            }
        }

        private var edge: Color {
            if case .tinted(let tint) = tone { return tint.colour }
            return style.edge
        }
    }
}
