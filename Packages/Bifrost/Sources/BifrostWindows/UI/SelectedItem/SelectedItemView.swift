// The view of the selected session (docs/behaviour/actions.md, "The Selected Item panel"), in the
// Selected Item panel and in the details of an Overview. From the top:
// 1. the row icon, the name (its tooltip is aliasTip) and an info icon when there's a notice, then
//    the state in words, and an error of the actions with its close button;
// 2. a button for each action, then the watch button;
// 3. what the session waits for, with the button that opens it, or its last response;
// 4. its agents: the counts, and the list under them when it's open;
// 5. the facts, with "-" for no value;
// 6. the send box with its keys, or why it's off. It stays at the bottom while the rest scrolls,
//    and in a low panel it scrolls too.
// With no selected row it says "No session selected.", with the notice line and the error line at
// the bottom.
//
// SelectedItemModel gives the content as values (SelectedItemDetails) and runs the actions. No
// SwiftUI control of the view is focusable (the section "The UI" of the architecture design). The
// AppKit send box and the list of agents take the focus.
import AppKit
import BifrostKeyboard
import BifrostLook
import BifrostSessions
import SwiftUI

// In layout units.
enum DetailsSize {
    static let side = 16.0
    static let sign = 14.0
    static let label = 96.0
    // From here on the state of an agent has a column of its own.
    static let wide = 600.0
    // Below this height the send box scrolls with the rest.
    static let low = 240.0
}

package struct SelectedItemView: View {
    let model: SelectedItemModel
    // The body keeps these two, so their focus stays while the content changes.
    let sendBox: SendBoxView
    let agents: AgentsFocusView

    package var body: some View {
        let style = PanelStyle(look: model.look)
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
                let isLow = size.height < style.points(DetailsSize.low)
                VStack(spacing: 0) {
                    ScrollView(.vertical) {
                        DetailsView(
                            details: details, style: style, model: model, agents: agents,
                            isWide: size.width >= style.points(DetailsSize.wide))
                        if isLow { send(details, style) }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .modifier(
                        FollowsPick(picked: agents.state.hasKeys ? details.agents?.picked : nil)
                    )
                    .id(details.sessionId)
                    if !isLow { send(details, style) }
                }
            }
        }
        .font(style.font(.name))
        .foregroundStyle(Look.text.color)
    }

    private func send(_ details: SelectedItemDetails, _ style: PanelStyle) -> some View {
        SendArea(box: sendBox, hint: model.sendHint(details.sessionId), style: style)
    }
}

private struct DetailsView: View {
    let details: SelectedItemDetails
    let style: PanelStyle
    let model: SelectedItemModel
    let agents: AgentsFocusView
    let isWide: Bool

    var body: some View {
        // The header of the agents stays at the top while their list scrolls. The parts above it
        // and below it are sections with no header, so it goes away with its list.
        LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
            VStack(alignment: .leading, spacing: 0) {
                NameLine(details: details, style: style)
                StateView(state: details.state, style: style)
                if let status = details.status, status.kind == .error {
                    ErrorLineView(
                        text: status.text, metrics: style.metrics, close: model.closeErrors
                    )
                    .padding(.top, style.points(8))
                }
                actions
                if let prompt = details.prompt {
                    PromptView(prompt: prompt, style: style) {
                        model.runner.run($0, details.sessionId)
                    }
                }
                if let last = details.last {
                    SectionTitle(text: last.heading, style: style)
                    ProseText(text: last.text, colour: Look.text, style: style)
                }
            }
            .padding(.horizontal, style.points(DetailsSize.side))
            if let section = details.agents {
                Section {
                    AgentsLines(
                        section: section, style: style, isWide: isWide,
                        hasKeys: agents.state.hasKeys
                    ) { line in
                        model.pick(line, details.sessionId)
                        agents.window?.makeFirstResponder(agents)
                    }
                } header: {
                    AgentsHeader(section: section, key: agentsKey, style: style) {
                        model.toggleAgents(details.sessionId)
                    }
                }
            }
            Facts(details: details, style: style)
                .padding(.horizontal, style.points(DetailsSize.side))
        }
        .background(alignment: .topLeading) {
            if details.agents?.isOpen == true { AgentsFocusSlot(view: agents) }
        }
        .padding(.top, style.points(14))
        .padding(.bottom, style.points(20))
    }

    // The slot has this name once the Overview has its key.
    private var agentsKey: String? {
        KeySlot("show-agents:key").flatMap(model.overviews.shownKey)
    }

    private var actions: some View {
        // At this gap all ten are in one line in the details of an Overview.
        WrapLayout(gap: style.points(3)) {
            ForEach(details.buttons) { item in
                ActionButton(item: item, style: style) { item, anchor in
                    model.press(item, sessionId: details.sessionId, anchor: anchor)
                }
            }
        }
        // The icons have a space of their own round them, so they start a little further left.
        .padding(.leading, style.points(-4))
        .padding(.top, style.points(8))
    }
}

// While the arrows move through the agents, the picked one stays in view, and clear of the counts
// at the top.
private struct FollowsPick: ViewModifier {
    let picked: String?

    func body(content: Content) -> some View {
        ScrollViewReader { scroll in
            content.onChange(of: picked) { _, line in
                if let line { scroll.scrollTo(line, anchor: .center) }
            }
        }
    }
}

// MARK: - The top

private struct NameLine: View {
    let details: SelectedItemDetails
    let style: PanelStyle

    var body: some View {
        let drop = style.points(4)
        HStack(alignment: .firstTextBaseline, spacing: style.points(8)) {
            SessionIcon(look: details.icon, unit: style.points(1))
                .frame(width: style.points(18), height: style.points(18))
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - drop }
            Text(details.name)
                .font(style.font(.heading, weight: .semibold))
                .foregroundStyle(Look.strong.color)
                .background(TipAnchor(text: details.nameTip, side: .top))
                .frame(maxWidth: .infinity, alignment: .leading)
            if let status = details.status, status.kind != .error {
                StatusIcon(status: status, style: style)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - drop }
            }
        }
        .onChange(of: details.status?.text) { _, text in
            // A screen reader hears a new error or notice.
            guard let text, let app = NSApp else { return }
            NSAccessibility.post(
                element: app, notification: .announcementRequested,
                userInfo: [
                    .announcement: text,
                    .priority: NSAccessibilityPriorityLevel.medium.rawValue,
                ])
        }
    }
}

private struct StateView: View {
    let state: StateLine
    let style: PanelStyle

    var body: some View {
        HStack(alignment: .top, spacing: style.points(8)) {
            ActivitySign(sign: state.words.sign, style: style).padding(.top, style.points(2))
            VStack(alignment: .leading, spacing: 0) {
                ActivityText(words: state.words, time: state.time)
                if let tool = state.lastTool {
                    Text("Last activity - \(Text(tool).foregroundStyle(Look.text.color))")
                        .foregroundStyle(Look.second.color)
                }
            }
        }
        .padding(.top, style.points(3))
    }
}

// The words of a state, each piece in its colour.
struct ActivityText: View {
    let words: ActivityWords
    var time: String?

    var body: some View {
        let state = Text(words.state).foregroundStyle(stateColour)
        let line = words.rest.reduce(state) { line, piece in
            Text("\(line)\(Text(piece.text).foregroundStyle(Self.colour(piece.style)))")
        }
        let end = Text(time.map { " · \($0)" } ?? "").foregroundStyle(Look.second.color)
        Text("\(line)\(end)").fixedSize(horizontal: false, vertical: true)
    }

    // Only a box has a colour here. A state without one reads like the rest.
    private var stateColour: Color {
        switch words.tone {
        case .red: Look.failed.color
        case .yellow: Look.needsYou.color
        case .active, .dim, .parked: Look.text.color
        }
    }

    private static func colour(_ style: ActivityWords.Piece.Style) -> Color {
        switch style {
        case .plain: Look.text.color
        case .quiet: Look.second.color
        case .amber: Look.needsYou.color
        }
    }
}

// The info icon of a notice: 14 units in a square of 16, with the text as its tooltip.
private struct StatusIcon: View {
    let status: StatusMark
    let style: PanelStyle

    var body: some View {
        ButtonIcon(icon: .info, size: style.points(14))
            .foregroundStyle(style.dim)
            .frame(width: style.points(16), height: style.points(16))
            .background(TipAnchor(text: status.text, side: .top))
            .accessibilityElement()
            .accessibilityLabel(status.text)
    }
}

// The row icon of the Overview in the name line.
private struct SessionIcon: NSViewRepresentable {
    let look: SessionIconLook
    let unit: CGFloat

    func makeNSView(context: Context) -> SessionIconView {
        SessionIconView(frame: .zero)
    }

    func updateNSView(_ view: SessionIconView, context: Context) {
        view.show(look, unit: unit)
    }
}

// MARK: - The parts

struct SectionTitle: View {
    let text: String
    let style: PanelStyle

    var body: some View {
        Text(text)
            .font(style.font(.second, weight: .medium))
            .foregroundStyle(Look.faint.color)
            .padding(.top, style.points(16))
            .padding(.bottom, style.points(4))
            .accessibilityAddTraits(.isHeader)
    }
}

private struct ProseText: View {
    let text: String
    let colour: TokenColour
    let style: PanelStyle

    var body: some View {
        // Verbatim, as nothing a session wrote is a key of a translation.
        Text(verbatim: text)
            .font(style.font(.prose))
            .lineSpacing(style.points(3))
            .foregroundStyle(colour.color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// The words of a button with its key after them.
struct KeyedLabel: View {
    let text: String
    let key: String?
    let style: PanelStyle

    var body: some View {
        HStack(spacing: style.points(7)) {
            Text(text)
            if let key {
                Text(key).font(style.font(.second)).foregroundStyle(Look.second.color)
                    .accessibilityHidden(true)
            }
        }
    }
}

private struct PromptView: View {
    let prompt: PromptBox
    let style: PanelStyle
    let open: (ActionID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch prompt.ask {
            case .questions(let questions):
                ForEach(Array(questions.enumerated()), id: \.offset) { index, question in
                    ProseText(text: question.text, colour: Look.strong, style: style)
                        .padding(.top, index == 0 ? 0 : style.points(10))
                    ForEach(Array(question.choices.enumerated()), id: \.offset) { index, choice in
                        ProseText(text: choice, colour: Look.text, style: style)
                            .padding(.top, index == 0 ? style.points(6) : style.points(2))
                    }
                }
            case .approval(let label, let text):
                Text(label).foregroundStyle(Look.second.color)
                Text(verbatim: text)
                    .foregroundStyle(Look.strong.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, style.points(8))
                    .padding(.vertical, style.points(4))
                    .background(Look.field.color)
                    .overlay { edge }
                    .padding(.top, style.points(4))
            case .several:
                ProseText(text: PromptBox.unknownText, colour: Look.text, style: style)
            case nil: EmptyView()
            }
            if let way = prompt.way {
                OpenSessionButton(title: way.label, style: style) { open(way.action) }
                    .padding(.top, prompt.ask == nil ? 0 : style.points(8))
            }
        }
        .padding(.horizontal, style.points(12))
        .padding(.top, style.points(10))
        .padding(.bottom, style.points(12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Look.sideBar.color)
        .overlay { edge }
        .padding(.top, style.points(12))
    }

    private var edge: some View {
        Rectangle().strokeBorder(Look.hairline.color, lineWidth: style.points(1))
            .accessibilityHidden(true)
    }
}

// MARK: - The facts

private struct Facts: View {
    let details: SelectedItemDetails
    let style: PanelStyle

    var body: some View {
        VStack(alignment: .leading, spacing: style.points(2)) {
            ForEach(details.facts) { fact in
                HStack(alignment: .firstTextBaseline, spacing: style.points(10)) {
                    Text(fact.label)
                        .foregroundStyle(Look.faint.color)
                        .frame(width: style.points(DetailsSize.label), alignment: .leading)
                    if fact.label == SelectedItemDetails.contextLabel {
                        ContextValue(context: details.context, style: style)
                    } else {
                        value(fact)
                    }
                }
            }
        }
        .padding(.top, style.points(10))
        .overlay(alignment: .top) {
            Look.hairline.color.frame(height: style.points(1)).accessibilityHidden(true)
        }
        .padding(.top, style.points(16))
    }

    private func value(_ fact: FactRow) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: fact.value)
                .foregroundStyle((fact.colour ?? Look.text).color)
                .background(fact.tip.map { TipAnchor(text: $0, side: .top) })
            if let warning = fact.warning {
                Text(verbatim: warning).foregroundStyle(Look.needsYou.color)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// The percent, then the bar. The bar is empty with no percent.
private struct ContextValue: View {
    let context: ContextBar
    let style: PanelStyle

    var body: some View {
        HStack(spacing: style.points(8)) {
            Text(context.text).fixedSize()
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Rectangle().fill(style.edge)
                    Rectangle().fill(context.colour.color)
                        .frame(width: proxy.size.width * context.fill / 100)
                }
            }
            .frame(maxWidth: style.points(160))
            .frame(height: style.points(4))
            .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - The send box

private struct SendArea: View {
    let box: SendBoxView
    let hint: String?
    let style: PanelStyle

    var body: some View {
        VStack(alignment: .leading, spacing: style.points(5)) {
            SendBoxSlot(box: box, metrics: style.metrics)
                .frame(maxWidth: .infinity)
                .frame(height: SendBoxView.height(metrics: style.metrics))
            Group {
                if let hint {
                    Text(hint).fixedSize(horizontal: false, vertical: true)
                } else {
                    WrapLayout(gap: style.points(12)) {
                        BoxKey(key: "↵", text: "Send", style: style)
                        BoxKey(key: "⇧ ↵", text: "New line", style: style)
                    }
                }
            }
            .font(style.font(.note))
            .foregroundStyle(Look.second.color)
        }
        .padding(.horizontal, style.points(DetailsSize.side))
        .padding(.top, style.points(10))
        .padding(.bottom, style.points(12))
        .overlay(alignment: .top) {
            Look.hairline.color.frame(height: style.points(1)).accessibilityHidden(true)
        }
    }
}

// A key in its frame, then what it does.
private struct BoxKey: View {
    let key: String
    let text: String
    let style: PanelStyle

    var body: some View {
        HStack(spacing: style.points(4)) {
            KeyFrame(key: key, style: style)
            Text(text)
        }
    }
}

struct KeyFrame: View {
    let key: String
    let style: PanelStyle

    var body: some View {
        Text(key)
            .font(style.font(.second))
            .foregroundStyle(Look.text.color)
            .padding(.horizontal, style.points(4))
            .frame(minWidth: style.points(17), minHeight: style.points(15))
            .background(Look.field.color)
            .overlay {
                Rectangle().strokeBorder(Look.controlEdge.color, lineWidth: style.points(1))
                    .accessibilityHidden(true)
            }
    }
}

// The AppKit send box in the view. The body makes the box one time and keeps it, so the slot
// gives that box to SwiftUI and gives it the metrics of the Interface scale.
private struct SendBoxSlot: NSViewRepresentable {
    let box: SendBoxView
    let metrics: CanvasMetrics

    func makeNSView(context: Context) -> SendBoxView {
        box.setMetrics(metrics)
        return box
    }

    func updateNSView(_ box: SendBoxView, context: Context) {
        if box.metrics != metrics { box.setMetrics(metrics) }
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
                .font(style.font(.prose))
                .foregroundStyle(Look.second.color)
                .padding(.horizontal, style.points(DetailsSize.side))
                .padding(.vertical, style.points(14))
            Spacer(minLength: 0)
            if let notice {
                Text(notice)
                    .foregroundStyle(Look.second.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, style.points(8))
                    .overlay(alignment: .top) { EdgeLineView(metrics: style.metrics) }
            }
            if let error {
                ErrorLineView(text: error, metrics: style.metrics, close: close)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
