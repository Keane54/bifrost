// The view of the selected session (docs/behaviour/actions.md, "The Selected Item panel"), in the
// Selected Item panel and in the details of an Overview. From the top:
// 1. the header, with the name, the state, the context and the main button, and under it an error
//    of the actions with its close button;
// 2. the question, the approval or the error, which scrolls in itself when it's long;
// 3. the tabs Last response, Activity and Info. What's in the tab scrolls, and the rest stays;
// 4. the send box.
// In a very low panel all of it scrolls. With no selected row it says "No session selected.", with
// the notice line and the error line at the bottom.
//
// SelectedItemModel gives the content as values (SelectedItemDetails) and runs the actions. No
// SwiftUI control of the view is focusable (the section "The UI" of the architecture design). The
// AppKit send box, the list of agents and the text of a response take the focus.
import AppKit
import BifrostLook
import BifrostSessions
import SwiftUI

// In layout units.
enum DetailsSize {
    static let side = 14.0
    static let sign = 14.0
    static let label = 92.0
    // Below this height all of it scrolls.
    static let low = 260.0
}

package struct SelectedItemView: View {
    let model: SelectedItemModel
    // The body keeps these, so the focus and what somebody reads stay while the content changes.
    let sendBox: SendBoxView
    let agents: AgentsFocusView
    let reader: ResponseReader

    package var body: some View {
        let style = PanelStyle(
            metrics: model.look.metrics, transparency: model.look.panelTransparency, isSoft: true)
        GeometryReader { viewport in
            // The times are in whole minutes, so looking again every 20 seconds is plenty.
            TimelineView(.periodic(from: .now, by: 20)) { _ in
                content(style, size: viewport.size)
            }
        }
    }

    // The content, which a test measures.
    @ViewBuilder
    func content(_ style: PanelStyle, size: CGSize) -> some View {
        Group {
            switch model.content {
            case .none(let notice, let error):
                ScrollView(.vertical) {
                    NoSelectionView(
                        notice: notice, error: error, style: style, close: model.closeErrors
                    )
                    .frame(minHeight: size.height, alignment: .topLeading)
                }
                .scrollBounceBehavior(.basedOnSize)
            case .details(let details):
                DetailsView(
                    details: details, style: style, size: size, model: model, sendBox: sendBox,
                    agents: agents, reader: reader)
            }
        }
        .font(style.font(.name))
        .tracking(Look.Role.name.tracking)
        .foregroundStyle(SoftLook.text.color)
        // The page beside the list, as in the PR Workspace, and not the black of the frame.
        .background(SoftLook.page.color)
    }
}

private struct DetailsView: View {
    let details: SelectedItemDetails
    let style: PanelStyle
    let size: CGSize
    let model: SelectedItemModel
    let sendBox: SendBoxView
    let agents: AgentsFocusView
    let reader: ResponseReader

    var body: some View {
        parts
            .onChange(of: shown(details.response), initial: true) {
                if reader.take(details.response, of: details.sessionId) { reader.toTop() }
            }
    }

    @ViewBuilder private var parts: some View {
        let response = reader.response(details.response, of: details.sessionId)
        let tab = details.tab(model.tab)
        VStack(spacing: 0) {
            if size.height < style.points(DetailsSize.low) {
                scrolling {
                    above(tab, response, isLow: true)
                    content(tab, response)
                    message
                }
            } else {
                above(tab, response, isLow: false)
                scrolling { content(tab, response) }.id(tab)
                message
            }
        }
    }

    // What a response is known by.
    private struct Shown: Equatable {
        var session: String
        var at: Int?
    }

    private struct Above: Equatable {
        var height: Double
        var shown: Shown
    }

    private func shown(_ response: ResponseText?) -> Shown {
        Shown(session: details.sessionId, at: response?.at)
    }

    // What's above the content of the tab. When a question comes or goes this gets higher or lower,
    // and the lines somebody's reading stay where they are on the screen.
    private func above(
        _ tab: SelectedItemTab, _ response: ResponseText?, isLow: Bool
    ) -> some View {
        let shown = shown(response)
        return VStack(spacing: 0) {
            top
            if let card = details.card {
                let box = PromptCardView(card: card, isGrey: details.isDismissed, style: style)
                if isLow {
                    box
                } else {
                    // As high as it is, up to its most, and what's in the tab has the rest.
                    ScrollView(.vertical) { box }
                        .scrollBounceBehavior(.basedOnSize)
                        .frame(maxHeight: mostCard)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            tabs(tab, response)
        }
        .onGeometryChange(for: Above.self) {
            Above(height: $0.size.height, shown: shown)
        } action: { old, new in
            if old.shown == new.shown { reader.keep(new.height - old.height) }
        }
    }

    // The rest of a panel that's just high enough has the header, the tabs, the send box and one
    // line of the response.
    private var mostCard: Double { min(size.height * 0.4, size.height - style.points(190)) }

    private func scrolling(@ViewBuilder _ content: () -> some View) -> some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background { ScrolledView(reader: reader) }
        }
        .scrollBounceBehavior(.basedOnSize)
        .onScrollGeometryChange(for: Double.self) {
            $0.contentOffset.y + $0.contentInsets.top
        } action: { _, offset in
            reader.offset = offset
        }
        .onDisappear { reader.offset = 0 }
        .frame(maxHeight: .infinity)
    }

    // MARK: - The parts

    @ViewBuilder private var top: some View {
        SelectedItemHeader(details: details, style: style, width: size.width, model: model)
        if let status = details.status, status.kind == .error {
            ErrorPart(text: status.text, style: style, close: model.closeErrors)
        }
    }

    private func tabs(_ tab: SelectedItemTab, _ response: ResponseText?) -> some View {
        SelectedItemTabs(
            details: details, tab: tab, isNarrow: size.width <= style.points(330),
            hasNew: tab == .response && response?.at != details.response?.at, style: style,
            choose: { model.tab = $0 },
            showNew: {
                reader.showNewest(details.response)
                reader.toTop()
            })
    }

    @ViewBuilder
    private func content(_ tab: SelectedItemTab, _ response: ResponseText?) -> some View {
        switch tab {
        case .response:
            if let response {
                ResponseView(response: response, style: style) {
                    model.press(details.main, details.sessionId)
                }
                .equatable()
                .padding(.horizontal, style.points(DetailsSize.side))
                .padding(.top, style.points(12))
                .padding(.bottom, style.points(16))
            }
        case .activity:
            ActivityTab(part: details.activity, style: style, focus: agents) {
                model.toggleAgent($0, details.sessionId)
            }
        case .info: InfoTab(facts: details.facts, style: style)
        }
    }

    private var message: some View {
        MessageView(sessionId: details.sessionId, box: sendBox, style: style)
    }
}

// MARK: - The error of the actions

private struct ErrorPart: View {
    let text: String
    let style: PanelStyle
    let close: @MainActor () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: style.points(8)) {
            Text(text).font(style.font(.note)).tracking(0)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            IconButton(icon: .x, label: "Close", tip: "Close", style: style, action: close)
                .padding(.vertical, style.points(-4))
        }
        .padding(.leading, style.points(DetailsSize.side))
        .padding(.trailing, style.points(6))
        .padding(.top, style.points(7))
        .padding(.bottom, style.points(8))
        .background(SoftLook.sideBar.color)
        .overlay(alignment: .leading) { Look.failed.color.frame(width: style.points(2)) }
        .overlay(alignment: .top) { HairLine() }
    }
}

// An icon of 24 square.
struct IconButton: View {
    let icon: IconName
    let label: String
    let tip: String
    let style: PanelStyle
    let action: @MainActor () -> Void

    var body: some View {
        Button(action: action) { ButtonIcon(icon: icon, size: style.points(14)) }
            .buttonStyle(
                IconButtonStyle(
                    style: style, colour: SoftLook.second.color,
                    hoverColour: SoftLook.strong.color, fills: true)
            )
            .frame(width: style.points(24), height: style.points(24))
            .focusable(false)
            .background(TipAnchor(text: tip, side: .top))
            .accessibilityLabel(label)
    }
}

// MARK: - The tabs

private struct SelectedItemTabs: View {
    let details: SelectedItemDetails
    let tab: SelectedItemTab
    let isNarrow: Bool
    let hasNew: Bool
    let style: PanelStyle
    let choose: (SelectedItemTab) -> Void
    let showNew: () -> Void

    var body: some View {
        HStack(spacing: style.points(isNarrow ? 12 : 16)) {
            ForEach(SelectedItemTab.allCases, id: \.self) { one in
                let running = one == .activity ? details.activity.running : 0
                Button {
                    choose(one)
                } label: {
                    HStack(spacing: style.points(6)) {
                        Text(one.title)
                        if running > 0 {
                            Text("(\(running))").font(style.font(.second))
                                .foregroundStyle(SoftLook.faint.color)
                        }
                    }
                }
                .buttonStyle(TabStyle(isOn: one == tab, style: style))
                .disabled(!details.has(one))
                .focusable(false)
                .accessibilityAddTraits(one == tab ? .isSelected : [])
            }
            Spacer(minLength: 0)
            if hasNew {
                Button("New response", action: showNew)
                    .buttonStyle(LookButtonStyle(style: style, small: true))
                    .focusable(false)
                    .padding(.trailing, style.points(4))
            } else if tab == .response, !isNarrow, let age = details.responseAge {
                Text(age).font(style.font(.second)).foregroundStyle(SoftLook.faint.color)
                    .fixedSize()
                    .padding(.trailing, style.points(8))
            }
        }
        .padding(.leading, style.points(DetailsSize.side))
        .padding(.trailing, style.points(6))
        .frame(height: style.points(34))
        .background(SoftLook.sideBar.color)
        .overlay(alignment: .top) { HairLine() }
        .overlay(alignment: .bottom) { HairLine() }
    }

    private struct TabStyle: ButtonStyle {
        let isOn: Bool
        let style: PanelStyle

        func makeBody(configuration: Configuration) -> some View {
            Face(configuration: configuration, isOn: isOn, style: style)
        }

        private struct Face: View {
            let configuration: Configuration
            let isOn: Bool
            let style: PanelStyle
            @Environment(\.isEnabled) private var isEnabled
            @State private var isPointed = false

            var body: some View {
                configuration.label
                    .font(style.font(.name, weight: .medium))
                    .lineLimit(1)
                    .fixedSize()
                    .foregroundStyle(colour.color)
                    .frame(maxHeight: .infinity)
                    .overlay(alignment: .bottom) {
                        if isOn {
                            Look.accent.color.frame(height: style.points(Look.stripe))
                                .accessibilityHidden(true)
                        }
                    }
                    .contentShape(Rectangle())
                    .onHover { isPointed = $0 }
            }

            private var colour: TokenColour {
                guard isEnabled else { return .rgb(0x6a, 0x6a, 0x6a) }
                return isOn || isPointed ? SoftLook.strong : SoftLook.second
            }
        }
    }
}

// MARK: - Info

private struct InfoTab: View {
    let facts: [FactRow]
    let style: PanelStyle

    var body: some View {
        VStack(alignment: .leading, spacing: style.points(8)) {
            ForEach(facts) { fact in FactLine(fact: fact, style: style) }
        }
        .padding(.horizontal, style.points(DetailsSize.side))
        .padding(.top, style.points(16))
        .padding(.bottom, style.points(16))
    }
}

struct FactLine: View {
    let fact: FactRow
    let style: PanelStyle

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: style.points(10)) {
            Text(fact.label)
                .foregroundStyle(SoftLook.faint.color)
                .frame(width: style.points(DetailsSize.label), alignment: .leading)
            VStack(alignment: .leading, spacing: style.points(3)) {
                Text(verbatim: fact.value)
                    .foregroundStyle((fact.colour ?? SoftLook.text).color)
                    .background(fact.tip.map { TipAnchor(text: $0, side: .top) })
                if let warning = fact.warning {
                    Text(verbatim: warning).foregroundStyle(Look.needsYou.color)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - No session

// The text at the top, then the notice line and the error line at the bottom. The space between
// them fills the panel, as the scroll view gives the content at least the height of the panel.
private struct NoSelectionView: View {
    let notice: String?
    let error: String?
    let style: PanelStyle
    let close: @MainActor () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(SelectedItemModel.noSelection)
                .font(style.font(.prose)).tracking(0)
                .foregroundStyle(SoftLook.second.color)
                .padding(style.points(DetailsSize.side))
            Spacer(minLength: 0)
            if let notice {
                Text(notice).font(style.font(.note)).tracking(0)
                    .foregroundStyle(SoftLook.second.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, style.points(DetailsSize.side))
                    .padding(.vertical, style.points(8))
                    .overlay(alignment: .top) { HairLine() }
            }
            if let error { ErrorPart(text: error, style: style, close: close) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
