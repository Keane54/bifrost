// The view of the Daily update panel (docs/behaviour/daily-update.md, "The panel"; the model is
// DailyUpdatePanelModel). From the top:
// - The status line: the state, Refresh and Skip today (Undo after a skip), then the deadline,
//   the time of the last refresh and the count of the items that fit no area. A click on the
//   count shows those items.
// - The reason of a failed run.
// - One tab for each area that is on, with a marker on a tab that is not sent, and the two lengths.
// - The shown tab: the day of a draft from an earlier one, the offer of a new draft beside a
//   changed one, the draft (DraftEditor), what's behind it, and at the foot Copy, Mark as sent
//   ("Sent at 09:31" with Undo after it), Send, which is off with its tip, and Redo draft.
// The draft is what you read and write, so it's the darkest part and gets most of the room. What's
// behind it is under it, or beside it in a wide panel: the evidence of a draft that Bifrost wrote
// from the user's repositories (DailyEvidenceView), or else the items that moved (a click opens an
// https link). With no area on, the panel has a short text and a button to Settings > Daily update.
// With no service, it says why. The look is the one of the rebuilt panels (DailyLook).
import AppKit
import BifrostDailyUpdate
import BifrostLook
import SwiftUI

package struct DailyUpdatePanel: View {
    let model: DailyUpdatePanelModel

    package init(model: DailyUpdatePanelModel) {
        self.model = model
    }

    package var body: some View {
        let style = model.style
        Group {
            switch model.shown {
            case .starting:
                Color.clear
            case .unavailable(let text):
                Text(text).note(style)
                    .padding(style.points(DailySize.side))
            case .noArea:
                VStack(alignment: .leading, spacing: style.points(12)) {
                    Text(DailyUpdatePanelModel.setUpText).note(style)
                    Button(DailyUpdatePanelModel.openSettingsButton) { model.openSettings() }
                        .buttonStyle(LookButtonStyle(style: style, main: true))
                }
                .padding(style.points(DailySize.side))
            case .tabs:
                if let snapshot = model.snapshot {
                    DailyContent(model: model, snapshot: snapshot, style: style)
                }
            }
        }
        .font(style.font(.name))
        .foregroundStyle(Look.text.color)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .focusEffectDisabled()
    }
}

// The panel with its tabs. A panel that's too low for all of it scrolls as a whole.
private struct DailyContent: View {
    let model: DailyUpdatePanelModel
    let snapshot: DailySnapshot
    let style: PanelStyle

    var body: some View {
        GeometryReader { space in
            ScrollView(.vertical) {
                parts(isNarrow: space.size.width < style.points(DailySize.narrow))
                    .frame(minHeight: space.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func parts(isNarrow: Bool) -> some View {
        VStack(spacing: 0) {
            StatusLine(model: model, snapshot: snapshot, style: style)
            edge
            if model.showsUnplaced, !snapshot.unplaced.isEmpty {
                ItemList(model: model, items: snapshot.unplaced, style: style)
                    .frame(
                        height: style.points(
                            DailySize.row * Double(min(snapshot.unplaced.count, 6))))
                edge
            }
            messages
            TabBar(model: model, snapshot: snapshot, hasLengths: !isNarrow, style: style)
            edge
            if let tab = model.shownTab {
                AreaTab(model: model, tab: tab, isNarrow: isNarrow, style: style)
                    .id(tab.id)
            }
            if let error = model.error {
                ErrorLineView(text: error, metrics: style.metrics) { model.closeError() }
            }
        }
    }

    // Why the last run failed, and what a good one couldn't read.
    @ViewBuilder
    private var messages: some View {
        let failures = [snapshot.failure?.text, snapshot.rewriteFailure].compactMap(\.self)
        let notices = model.noticeTexts
        if !failures.isEmpty || !notices.isEmpty {
            VStack(alignment: .leading, spacing: style.points(4)) {
                ForEach(failures, id: \.self) { DailySignedLine(text: $0, style: style) }
                ForEach(notices, id: \.self) { Text($0).note(style, Look.second) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, style.points(DailySize.side))
            .padding(.vertical, style.points(DailySize.gap))
            edge
        }
    }

    private var edge: some View { EdgeLineView(metrics: style.metrics) }
}

// The state, the buttons that act on the day, and the details of the day. In a narrow panel the
// buttons go under the state.
private struct StatusLine: View {
    let model: DailyUpdatePanelModel
    let snapshot: DailySnapshot
    let style: PanelStyle

    var body: some View {
        let details = [model.dueText, model.refreshText].compactMap { $0 }
        VStack(alignment: .leading, spacing: style.points(2)) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: style.points(DailySize.gap)) {
                    state.fixedSize()
                    Spacer(minLength: 0)
                    buttons
                }
                VStack(alignment: .leading, spacing: style.points(6)) {
                    state
                    buttons
                }
            }
            if !details.isEmpty || model.unplacedText != nil {
                WrapLayout(gap: style.points(12), lineGap: style.points(2)) {
                    ForEach(details, id: \.self) { Text($0).foregroundStyle(Look.second.color) }
                    if let unplaced = model.unplacedText {
                        Button(unplaced) { model.toggleUnplaced() }.buttonStyle(DailyLinkStyle())
                    }
                }
                .font(style.font(.second))
                .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, style.points(DailySize.side))
        .padding(.vertical, style.points(DailySize.gap))
    }

    private var state: some View {
        HStack(spacing: style.points(6)) {
            Text(model.statusText)
                .font(style.font(.name, weight: .semibold))
                .foregroundStyle(Look.strong.color)
            if snapshot.isRunning { DailySpinner(style: style) }
        }
    }

    private var buttons: some View {
        HStack(spacing: style.points(DailySize.gap)) {
            Button("Refresh") { model.refresh() }.disabled(!model.canRefresh)
            switch model.skipAction {
            case .skip: Button("Skip today") { model.skipToday() }
            case .undo: Button("Undo") { model.undoSkip() }
            case nil: EmptyView()
            }
        }
        .buttonStyle(LookButtonStyle(style: style, small: true))
    }
}

// One tab for each area that is on, with the marker of a tab that is not sent, and at the end the
// two lengths of the shown one.
private struct TabBar: View {
    let model: DailyUpdatePanelModel
    let snapshot: DailySnapshot
    let hasLengths: Bool
    let style: PanelStyle

    var body: some View {
        let shown = model.shownTab
        HStack(spacing: style.points(DailySize.gap)) {
            ScrollView(.horizontal) {
                HStack(spacing: 0) {
                    ForEach(snapshot.tabs) { tab in
                        let marker = model.marker(tab)
                        Button {
                            model.choose(tab.id)
                        } label: {
                            HStack(spacing: style.points(6)) {
                                Text(tab.name)
                                if marker {
                                    Rectangle().fill(Look.needsYou.color)
                                        .frame(
                                            width: style.points(Look.newSize),
                                            height: style.points(Look.newSize)
                                        )
                                        .accessibilityHidden(true)
                                }
                            }
                        }
                        .buttonStyle(DailyTabStyle(style: style, isOn: tab.id == shown?.id))
                    }
                }
            }
            .scrollIndicators(.never)
            if hasLengths, let shown {
                Lengths(model: model, tab: shown, style: style)
                    .padding(.trailing, style.points(DailySize.side))
            }
        }
        .frame(height: style.points(DailySize.bar))
    }
}

// Shorter and Longer, for a draft that Bifrost wrote from the repositories.
private struct Lengths: View {
    let model: DailyUpdatePanelModel
    let tab: DailySnapshot.Tab
    let style: PanelStyle

    var body: some View {
        if tab.work != nil, tab.sentAt == nil {
            let isLonger = model.snapshot?.isLonger == true
            HStack(spacing: 0) {
                ForEach([false, true], id: \.self) { longer in
                    Button(longer ? DailyEvidence.more : DailyEvidence.less) {
                        model.setLonger(longer, of: tab.id)
                    }
                    .buttonStyle(
                        DailyTabStyle(style: style, isOn: longer == isLonger, side: 10)
                    )
                    .background(longer == isLonger ? Look.selectedQuiet.color : .clear)
                    .accessibilityAddTraits(longer == isLonger ? .isSelected : [])
                }
            }
            .disabled(!model.canRedo)
            .frame(height: style.points(DailySize.control))
            .overlay {
                Rectangle().strokeBorder(Look.controlEdge.color, lineWidth: style.points(1))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .fixedSize(horizontal: true, vertical: false)
        }
    }
}

// The shown tab: the offer of a new draft, the draft with what's behind it, and the buttons.
private struct AreaTab: View {
    let model: DailyUpdatePanelModel
    let tab: DailySnapshot.Tab
    let isNarrow: Bool
    let style: PanelStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if tab.hasDraft {
                if let old = model.oldDraftText(tab) {
                    Text(old).note(style, Look.second)
                        .padding(.horizontal, style.points(DailySize.side))
                        .padding(.vertical, style.points(6))
                    EdgeLineView(metrics: style.metrics)
                }
                if tab.work == nil, tab.pending != nil {
                    offer
                    EdgeLineView(metrics: style.metrics)
                }
                draft
            } else {
                Text(DailyUpdatePanelModel.noDraft).note(style, Look.second)
                    .padding(style.points(DailySize.side))
                Spacer(minLength: 0)
            }
            EdgeLineView(metrics: style.metrics)
            buttons
        }
    }

    private var draft: some View {
        GeometryReader { space in
            let isWide = space.size.width >= style.points(DailySize.sideBySide)
            let layout =
                isWide
                ? AnyLayout(HStackLayout(alignment: .top, spacing: 0))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            layout {
                editor
                Rectangle().fill(Look.hairline.color)
                    .frame(
                        width: isWide ? style.points(1) : nil,
                        height: isWide ? nil : style.points(1)
                    )
                    .accessibilityHidden(true)
                behind(most: isWide ? nil : space.size.height * DailySize.evidenceShare)
                    .frame(width: isWide ? style.points(DailySize.evidence) : nil)
                    .background(Look.sideBar.color)
            }
        }
        .frame(minHeight: style.points(DailySize.leastArea), maxHeight: .infinity)
    }

    // most is the height it may have under the draft, or nil beside it.
    @ViewBuilder
    private func behind(most: CGFloat?) -> some View {
        if tab.work != nil {
            DailyEvidenceView(model: model, tab: tab, style: style).frame(height: most)
        } else {
            let rows = style.points(DailySize.row) * CGFloat(max(tab.items.count, 1))
            let title = style.points(DailySize.bar)
            VStack(alignment: .leading, spacing: 0) {
                Text(model.movedHeader(tab))
                    .font(style.font(.second))
                    .foregroundStyle(Look.second.color)
                    .lineLimit(1)
                    .padding(.horizontal, style.points(DailySize.side))
                    .frame(height: title)
                if tab.items.isEmpty {
                    Text(DailyUpdatePanelModel.nothingMoved).note(style)
                        .padding(.horizontal, style.points(DailySize.side))
                    Spacer(minLength: 0)
                } else {
                    ItemList(model: model, items: tab.items, style: style)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: most.map { min($0, title + rows + style.points(DailySize.gap)) })
        }
    }

    private var offer: some View {
        WrapLayout(gap: style.points(DailySize.gap)) {
            HStack(spacing: style.points(6)) {
                Rectangle().fill(Look.new.color)
                    .frame(width: style.points(Look.newSize), height: style.points(Look.newSize))
                    .accessibilityHidden(true)
                Text(DailyUpdatePanelModel.newDraft).note(style)
            }
            Button("Use new draft") { model.usePending(tab.id) }
            Button("Keep mine") { model.keepMine(tab.id) }
        }
        .buttonStyle(LookButtonStyle(style: style, small: true))
        .padding(.horizontal, style.points(DailySize.side))
        .padding(.vertical, style.points(6))
    }

    private var editor: some View {
        DraftEditor(
            draft: tab.draft, font: Fonts.look(.prose, metrics: style.metrics),
            boldFont: Fonts.look(.prose, weight: .semibold, metrics: style.metrics),
            edit: { model.edit(tab.id, $0) }, caret: { model.caret(at: $0, in: $1, of: tab.id) }
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Look.field.color)
    }

    // After a send, the update can be kept as an example. Without a repository only the first three
    // examples are used, and this would be the last.
    @ViewBuilder
    private var example: some View {
        if tab.sentAt != nil, tab.work != nil {
            if model.kept == tab.id {
                Text(DailyEvidence.exampleKept).foregroundStyle(Look.second.color)
            } else {
                Button(DailyEvidence.keepExample) { Task { await model.keepExample(tab.id) } }
                    .buttonStyle(DailyLinkStyle())
            }
        }
    }

    // Copy is the one to press, until the update is sent.
    private var buttons: some View {
        let state = model.buttons(tab)
        let plain = LookButtonStyle(style: style, small: true)
        return WrapLayout(gap: style.points(DailySize.gap)) {
            Button(state.copyLabel) { model.copy(tab.id) }
                .buttonStyle(
                    LookButtonStyle(
                        style: style, main: state.copy && state.sent == nil, small: true)
                )
                .disabled(!state.copy)
            if let sent = state.sent {
                Text(sent)
                Button("Undo") { model.undoSent(tab.id) }.buttonStyle(plain)
                example
            } else {
                Button("Mark as sent") { model.markSent(tab.id) }
                    .buttonStyle(plain)
                    .disabled(!state.markSent)
            }
            Button(state.sendLabel) {}
                .buttonStyle(plain)
                .disabled(!state.send)
                .background(TipAnchor(text: state.sendTip, side: .top))
            Button("Redo draft") { Task { await model.redo(tab.id) } }
                .buttonStyle(plain)
                .disabled(!state.redo)
            if isNarrow { Lengths(model: model, tab: tab, style: style) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, style.points(DailySize.side))
        .padding(.vertical, style.points(DailySize.gap))
    }
}

// The tickets and the PRs: the ID, the title and the change of state. An item with an https link
// is a button that opens it. The list scrolls when it is long.
private struct ItemList: View {
    let model: DailyUpdatePanelModel
    let items: [DailyItem]
    let style: PanelStyle

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    row(item).frame(height: style.points(DailySize.row))
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    @ViewBuilder
    private func row(_ item: DailyItem) -> some View {
        let parts = HStack(alignment: .firstTextBaseline, spacing: style.points(DailySize.gap)) {
            Text(item.id)
                .font(style.font(.second)).foregroundStyle(Look.second.color)
                .fixedSize()
            Text(item.title)
                .lineLimit(1).truncationMode(.tail)
                .frame(minWidth: style.points(60), alignment: .leading)
            Spacer(minLength: 0)
            if let change = DailyUpdatePanelModel.change(of: item) {
                Text(change)
                    .font(style.font(.second)).foregroundStyle(Look.second.color)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
        }
        .padding(.horizontal, style.points(DailySize.side))
        if DailyUpdatePanelModel.link(of: item) != nil {
            Button { model.open(item) } label: { parts }.buttonStyle(LinkRowStyle())
        } else {
            parts
        }
    }
}

// A row that acts as a button.
private struct LinkRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Row(configuration: configuration) }

    private struct Row: View {
        let configuration: Configuration
        @State private var hovered = false

        var body: some View {
            let colour = configuration.isPressed ? Look.selected : hovered ? Look.hover : nil
            configuration.label
                .frame(maxHeight: .infinity)
                .background(colour?.color ?? .clear)
                .contentShape(Rectangle())
                .onHover { hovered = $0 }
        }
    }
}
