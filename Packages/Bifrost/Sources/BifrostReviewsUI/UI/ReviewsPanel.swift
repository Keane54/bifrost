// The Reviews panel (docs/behaviour/reviews.md, "The panel"): the For review, My PRs, Reviewed and
// Closed tabs, each with its count, the rows of the tab, Refresh and "Updated <time>", the
// Requires trust strip (TrustStrip), the line of gh when a poll fails, the question about pushing
// merges, the hint of the automatic comment handling, and on Reviewed and Closed the strip with
// Clear all. Reviewed shows its rows under the header of their group, which folds them. SwiftUI in
// one NSHostingView (ReviewsPanels). The model (ReviewsPanelModel) gives each text and each state,
// so the view only lays them out. The rows are not focusable, and the panel never takes the focus.
import AppKit
import BifrostFoundation
import BifrostLook
import BifrostReviews
import SwiftUI

package struct ReviewsPanel: View {
    package let model: ReviewsPanelModel
    // The frames of the rows, for the row menu and Cmd+click (ReviewsHost).
    package let frames = ItemFrames<PRKey>()
    // The frames of the x of the Reviewed and Closed rows, so a Cmd+click on an x clears its row
    // rather than opening the PR (ReviewsHost).
    package let clears = ItemFrames<PRKey>()
    // The coordinate space of the frames: the panel.
    nonisolated static let rowSpace = "reviews-panel"

    package init(model: ReviewsPanelModel) {
        self.model = model
    }

    package var body: some View {
        let metrics = model.metrics
        VStack(alignment: .leading, spacing: 0) {
            if model.showsTabs { ReviewsTabBar(model: model, metrics: metrics) }
            if !model.trustRows.isEmpty { TrustStrip(model: model, metrics: metrics) }
            if model.asksAboutPushes { pushQuestion(metrics) }
            if model.showsHint { hint(metrics) }
            if model.showsClearStrip { clearStrip(metrics) }
            content(metrics)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            // The gh line stays until a poll works, and the line of a part answer until a whole one
            // comes, so neither has a close button.
            if let line = model.ghLine ?? model.gapLine {
                ErrorLineView(text: line, metrics: metrics, close: nil)
            }
            ForEach(model.links.refused.all) { refused in
                ErrorLineView(text: refused.text, metrics: metrics, link: link(of: refused)) {
                    model.links.refused.clear(refused.id)
                }
            }
            if let error = model.error {
                ErrorLineView(text: error, metrics: metrics) { model.closeError() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .font(model.style.font)
        .foregroundStyle(ThemeTokens.text.color)
        .coordinateSpace(.named(ReviewsPanel.rowSpace))
        .focusable(false)
        .focusEffectDisabled()
    }

    private func link(of refused: RefusedApproval) -> ErrorLink? {
        switch refused.link {
        case .github: ErrorLink("Open on GitHub") { model.openOnGitHub(refused.id) }
        case .log: ErrorLink.why { model.links.showInLog(refused.id) }
        case nil: nil
        }
    }

    @ViewBuilder
    private func content(_ metrics: CanvasMetrics) -> some View {
        switch model.body {
        case .off:
            VStack(alignment: .leading, spacing: metrics.points(8)) {
                notice(ReviewsPanelModel.offText, metrics)
                OpenSettingsButton(label: ReviewsPanelModel.openSettingsText, style: model.style) {
                    model.openSettings()
                }
            }
            .padding(.horizontal, metrics.points(12))
            .padding(.vertical, metrics.points(8))
        case .starting:
            padded(notice(ReviewsSnapshot.checkingText, metrics), metrics)
        case .notice(let text):
            padded(notice(text, metrics), metrics)
        case .failed:
            Color.clear
        case .empty:
            VStack(alignment: .leading, spacing: 0) {
                padded(notice(ReviewsPanelModel.emptyText(for: model.tab), metrics), metrics)
                keptLines(metrics)
            }
        case .rows:
            rowList(metrics)
        }
    }

    // The lines of the list as the model gives them (listItems). On Reviewed and Closed a group's
    // header comes before its rows. A header isn't a row, so it has no frame and no row menu.
    private func rowList(_ metrics: CanvasMetrics) -> some View {
        let (frames, clears) = (frames, clears)
        let rowFlash = model.snapshot.rowFlash
        return ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(model.listItems.enumerated()), id: \.element.id) { index, item in
                    switch item {
                    case .header(let kind, let title, let open):
                        GroupHeader(
                            title: title, open: open, first: index == 0, style: model.style
                        ) { model.toggleGroup(kind) }
                    case .row(let row):
                        rowView(row, first: index == 0, rowFlash: rowFlash)
                    }
                }
                keptLines(metrics)
            }
        }
        .scrollIndicators(.automatic)
        .focusable(false)
        .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .named(ReviewsPanel.rowSpace))
        } action: {
            frames.visible = $0
            clears.visible = $0
        }
        .onDisappear {
            frames.listLeft()
            clears.listLeft()
        }
    }

    // A quiet line for each PR with text you never sent and no row, which opens it.
    private func keptLines(_ metrics: CanvasMetrics) -> some View {
        ForEach(model.keptPRs, id: \.self) { pr in
            Button {
                model.openKept(pr)
            } label: {
                Text(model.keptText(pr))
                    .foregroundStyle(ThemeTokens.textDim.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .focusable(false)
            .padding(.horizontal, metrics.points(12))
            .padding(.vertical, metrics.points(6))
        }
    }

    // A row of the list, with its frame for the row menu and Cmd+click.
    private func rowView(_ row: ReviewRow, first: Bool, rowFlash: Bool) -> some View {
        let frames = frames
        return ReviewRowView(
            model: model, row: row, first: first, rowFlash: rowFlash, style: model.style,
            clears: clears
        )
        .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .named(ReviewsPanel.rowSpace))
        } action: {
            frames.items[row.id] = $0
        }
        .onAppear { frames.itemAppeared(row.id) }
        .onDisappear { frames.itemLeft(row.id) }
    }

    // The strip under the tabs of Reviewed and Closed: the dim hint at the left and Clear all at
    // the right, which asks first.
    private func clearStrip(_ metrics: CanvasMetrics) -> some View {
        HStack(alignment: .center, spacing: metrics.points(8)) {
            Text(ReviewsPanelModel.clearHint)
                .foregroundStyle(ThemeTokens.textDim.color)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button(ReviewsPanelModel.clearAllText) { model.clearAll() }
                .buttonStyle(RowButtonStyle(tone: .plain, style: model.style))
                .focusable(false)
        }
        .padding(.horizontal, metrics.points(12))
        .padding(.vertical, metrics.points(6))
        .overlay(alignment: .bottom) { EdgeLineView(metrics: metrics) }
    }

    // Whether Bifrost goes on pushing merges by itself. Nothing's pushed until the answer is yes.
    private func pushQuestion(_ metrics: CanvasMetrics) -> some View {
        HStack(alignment: .center, spacing: metrics.points(8)) {
            Text(MergeText.question)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            ForEach([true, false], id: \.self) { yes in
                Button(yes ? "Yes" : "No") { model.answerPushes(yes) }
                    .buttonStyle(RowButtonStyle(tone: .plain, style: model.style))
                    .focusable(false)
                    .tip(MergeText.answer(yes))
            }
        }
        .padding(.horizontal, metrics.points(12))
        .padding(.vertical, metrics.points(8))
        .overlay(alignment: .bottom) { EdgeLineView(metrics: metrics) }
    }

    // The hint of the automatic comment handling, with Open Settings.
    private func hint(_ metrics: CanvasMetrics) -> some View {
        HStack(alignment: .top, spacing: metrics.points(8)) {
            Text(ReviewsPanelModel.autoFixHint)
                .foregroundStyle(ThemeTokens.textDim.color)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            OpenSettingsButton(label: ReviewsPanelModel.openSettingsText, style: model.style) {
                model.openSettings()
            }
        }
        .padding(.horizontal, metrics.points(12))
        .padding(.vertical, metrics.points(8))
        .overlay(alignment: .bottom) { EdgeLineView(metrics: metrics) }
    }

    private func notice(_ text: String, _ metrics: CanvasMetrics) -> some View {
        Text(text)
            .foregroundStyle(ThemeTokens.textDim.color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func padded(_ view: some View, _ metrics: CanvasMetrics) -> some View {
        view
            .padding(.horizontal, metrics.points(12))
            .padding(.vertical, metrics.points(8))
    }
}

// The tab bar: the four tabs with their counts, then "Updated <time>", Refresh and the button
// of the review window at the right. The open tab has the strong text colour and a line of 2 units
// under it. The count of a tab is red while the tab is hot. When the bar is tight it gives way one
// step at a time: "Updated" drops to its time, then the time goes and Refresh's tip says it,
// then the tabs narrow their padding, and last the tabs scroll sideways while the buttons stay
// where they are and the open tab scrolls into view.
private struct ReviewsTabBar: View {
    let model: ReviewsPanelModel
    let metrics: CanvasMetrics

    var body: some View {
        ViewThatFits(in: .horizontal) {
            bar(padding: 8, checked: model.lastChecked)
            bar(padding: 8, checked: model.lastCheckedTime)
            bar(padding: 8, checked: nil)
            bar(padding: 4, checked: nil)
            scrolling
        }
        .frame(height: metrics.points(22))
        .overlay(alignment: .bottom) { EdgeLineView(metrics: metrics) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tabs")
    }

    // The tabs with this padding at each side of a tab's text.
    private func tabs(padding: Double) -> some View {
        ForEach(ReviewsPanelModel.tabs, id: \.self) { tab in
            TabButton(
                title: Self.title(tab), count: model.count(tab), hot: model.isHot(tab),
                active: model.tab == tab, padding: padding, metrics: metrics
            ) { model.tab = tab }
            .id(tab)
        }
    }

    // One form of the bar: the tabs, then the time of the last check in this form, or none, and
    // Refresh.
    private func bar(padding: Double, checked: String?) -> some View {
        HStack(spacing: 0) {
            tabs(padding: padding)
            Spacer(minLength: metrics.points(8))
            if let checked {
                Text(checked)
                    .font(model.style.font(11))
                    .foregroundStyle(ThemeTokens.textDim.color)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.trailing, metrics.points(4))
            }
            buttons(hidesLastChecked: checked == nil)
                .padding(.trailing, metrics.points(4))
        }
    }

    // The last form: the tabs scroll sideways and Refresh stays outside the scroll, so it's
    // always there. The open tab scrolls into view when the bar takes this form and when it
    // changes.
    private var scrolling: some View {
        HStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 0) { tabs(padding: 4) }
                }
                .scrollIndicators(.hidden)
                .focusable(false)
                .onAppear { proxy.scrollTo(model.tab) }
                .onChange(of: model.tab) { _, tab in proxy.scrollTo(tab) }
            }
            buttons(hidesLastChecked: true)
                .padding(.horizontal, metrics.points(4))
        }
    }

    private func buttons(hidesLastChecked: Bool) -> some View {
        HStack(spacing: metrics.points(4)) {
            RefreshButton(model: model, hidesLastChecked: hidesLastChecked)
            OpenWindowButton(model: model)
        }
    }

    static func title(_ tab: ReviewsTab) -> String {
        switch tab {
        case .toReview: "For review"
        case .mine: "My PRs"
        case .reviewed: "Reviewed"
        case .closed: "Closed"
        }
    }
}

private struct TabButton: View {
    let title: String
    let count: Int
    let hot: Bool
    let active: Bool
    // The space at each side of the text, before the Interface scale.
    let padding: Double
    let metrics: CanvasMetrics
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: metrics.points(4)) {
                Text(title)
                Text(String(count))
                    .foregroundStyle(hot ? ThemeTokens.boxRed.color : colour)
            }
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, metrics.points(padding))
            .frame(maxHeight: .infinity)
            .foregroundStyle(colour)
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(active ? ThemeTokens.textStrong.color : .clear)
                    .frame(height: metrics.points(2))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressTintStyle())
        .focusable(false)
        .onHover { hovered = $0 }
        .accessibilityLabel("\(title), \(count)")
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var colour: Color {
        if active { return ThemeTokens.textStrong.color }
        return (hovered ? ThemeTokens.text : ThemeTokens.textDim).color
    }
}

// The Refresh button: the refresh icon of 12 in a button of 16, with its Bifrost tooltip. The icon
// turns as the loader of a review write does (TurningIcon) while a refresh that the user asked for
// runs. The button keeps its size, its tip and its click. While the tab bar has no room for the
// time of the last check, the tip says it (hidesLastChecked).
struct RefreshButton: View {
    let model: ReviewsPanelModel
    var hidesLastChecked = false

    // True while a refresh that the user asked for runs.
    var turning: Bool { model.isRefreshing }
    private var style: PanelStyle { model.style }

    var body: some View {
        Button(action: { model.refresh() }) {
            TurningIcon(
                turning: turning, icon: ButtonIcon(icon: .refreshCw, size: style.points(12))
            )
            .frame(width: style.points(16), height: style.points(16))
        }
        .buttonStyle(IconButtonStyle(style: style))
        .focusable(false)
        .accessibilityLabel(ReviewsPanelModel.refreshText)
        .background(
            TipAnchor(text: model.refreshTip(hidesLastChecked: hidesLastChecked), side: .top))
    }
}

// The button that opens the review window, with its key in the tip.
private struct OpenWindowButton: View {
    let model: ReviewsPanelModel
    private var style: PanelStyle { model.style }

    var body: some View {
        Button(action: { model.openWindow() }) {
            ButtonIcon(icon: .appWindow, size: style.points(12))
                .frame(width: style.points(16), height: style.points(16))
        }
        .buttonStyle(IconButtonStyle(style: style))
        .focusable(false)
        .accessibilityLabel(ReviewWindowText.open)
        .background(TipAnchor(text: model.windowTip, side: .top))
    }
}

// The header of a group of Reviewed: the chevron, which points down while the group is open, and
// the group's name with its count. The whole line is one button that folds the group or opens it
// again. Like a row, it has a line above it unless it's first in the list.
private struct GroupHeader: View {
    let title: String
    let open: Bool
    let first: Bool
    let style: PanelStyle
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: style.points(6)) {
                ButtonIcon(icon: .chevronRight, size: style.points(12))
                    .rotationEffect(.degrees(open ? 90 : 0))
                Text(title).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, style.points(6))
            .padding(.vertical, style.points(4))
        }
        .buttonStyle(IconButtonStyle(style: style, fills: true))
        .focusable(false)
        .overlay(alignment: .top) {
            if !first { EdgeLineView(metrics: style.metrics) }
        }
    }
}

// The Open Settings button of the panel, in the look of the buttons of a row.
private struct OpenSettingsButton: View {
    let label: String
    let style: PanelStyle
    let action: () -> Void

    var body: some View {
        Button(label, action: action)
            .buttonStyle(RowButtonStyle(tone: .plain, style: style))
            .focusable(false)
    }
}
