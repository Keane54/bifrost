// The card of a session in an Overview (docs/behaviour/overview.md, "The card"): what it asks, what
// it said last, and the buttons for it. It reads the same model as Selected Item
// (SelectedItemModel), so the two never say different things.
import AppKit
import BifrostKeyboard
import BifrostLook
import BifrostSessions
import SwiftUI

struct OverviewCardView: View {
    let spot: OverviewSpot
    let model: OverviewModel
    let item: SelectedItemModel?
    let sendBox: SendBoxView?
    let style: PanelStyle
    @State private var reader = ResponseReader()

    nonisolated static let width = 392.0
    nonisolated static let mostHeight = 560.0
    // The text starts under the name.
    private static let indent = 35.0
    private static let side = 13.0

    var body: some View {
        // The times are in whole minutes, so looking again every 20 seconds is plenty.
        TimelineView(.periodic(from: .now, by: 20)) { _ in
            let newest = details
            let details = kept(newest)
            VStack(alignment: .leading, spacing: 0) {
                header(newest: details?.response?.at == newest?.response?.at ? nil : newest)
                // Another session starts at the top of its own.
                ScrollView(.vertical) {
                    what(details).background { ScrolledView { reader.scrolled = $0 } }
                }
                .scrollBounceBehavior(.basedOnSize)
                .id(spot)
                if let sendBox, let session = spot.session,
                    asks(session, sendBox) || model.showsField(of: session)
                {
                    MessageView(sessionId: session, box: sendBox, style: style)
                        .padding(.leading, style.points(Self.indent - DetailsSize.side))
                        .padding(.top, style.points(8))
                        .onChange(of: session, initial: true) {
                            model.cardField = (session, sendBox)
                        }
                        .onDisappear { model.cardField = nil }
                }
                buttons(details)
            }
            .onChange(of: Newest(newest), initial: true) {
                guard let newest else { return }
                reader.take(
                    newest.response, of: newest.sessionId, shows: newest.cardHasResponse)
            }
        }
        .cardLook(style, label: line?.name ?? "")
    }

    private var row: SessionRow? {
        spot.session.flatMap { id in model.sessions.rows.first { $0.sessionId == id } }
    }

    private var line: OverviewLine? { model.line(spot) }

    private var details: SelectedItemDetails? {
        guard spot.session != nil, case .details(let details)? = item?.content else { return nil }
        return details
    }

    // What a response is known by.
    private struct Newest: Equatable {
        var session: String?
        var at: Int?
        var shows: Bool

        init(_ details: SelectedItemDetails?) {
            (session, at) = (details?.sessionId, details?.response?.at)
            shows = details?.cardHasResponse ?? false
        }
    }

    // With the response that somebody's reading, also once there's a newer one.
    private func kept(_ newest: SelectedItemDetails?) -> SelectedItemDetails? {
        guard var details = newest, details.cardHasResponse else { return newest }
        details.response = reader.response(details.response, of: details.sessionId)
        if details.response?.at != newest?.response?.at { details.isResponseOlder = true }
        return details
    }

    // MARK: - The header

    // newest has the response that waits, or is nil when it shows.
    private func header(newest: SelectedItemDetails?) -> some View {
        VStack(alignment: .leading, spacing: style.points(1)) {
            HStack(spacing: style.points(8)) {
                if let line {
                    TileSign(sign: line.sign, isDismissed: line.isDismissed, style: style)
                    Text(verbatim: line.name)
                        .font(Font(Fonts.ui(style.points(13), weight: .semibold) as CTFont))
                        .foregroundStyle(SoftLook.strong.color)
                        .lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                }
                Spacer(minLength: 0)
                IconButton(icon: .x, label: "Close", tip: "Close", style: style) {
                    model.closeCard()
                }
            }
            .frame(height: style.points(22))
            HStack(spacing: style.points(12)) {
                Text(about).lineLimit(1).layoutPriority(1)
                if let project = line?.project, !project.isEmpty {
                    Text(verbatim: project).lineLimit(1)
                }
                if let newest {
                    Spacer(minLength: 0)
                    Button("New response") { reader.showNewest(newest.response) }
                        .buttonStyle(QuietLink(isUnderlined: true))
                        .focusable(false).fixedSize()
                        .padding(.trailing, style.points(Self.side - 8))
                }
            }
            .foregroundStyle(SoftLook.second.color)
            .frame(height: style.points(18))
            .padding(.leading, style.points(Self.indent - Self.side))
        }
        .padding(.top, style.points(9))
        .padding(.leading, style.points(Self.side)).padding(.trailing, style.points(8))
    }

    // "Question, 4 min", or how many pull requests.
    private var about: String {
        switch spot {
        case .pulls(let need):
            let count = model.pulls?.count(need) ?? 0
            return "\(count) pull request\(count == 1 ? "" : "s")"
        case .trust, .start: return StartingSession.trustText
        case .row:
            let state = row.map { ActivityWords.of($0, now: model.nowMilliseconds).state } ?? ""
            let parts = [state, line?.stateAge ?? ""]
            return parts.filter { !$0.isEmpty }.joined(separator: ", ")
        }
    }

    // MARK: - What there is to read

    private func what(_ details: SelectedItemDetails?) -> some View {
        VStack(alignment: .leading, spacing: style.points(11)) {
            if spot == .trust {
                let folder = model.starting().compactMap(\.refused).first
                code(folder?.path ?? "")
            } else if let details {
                switch details.card {
                case .questions(let questions):
                    ForEach(Array(questions.enumerated()), id: \.offset) { _, question in
                        QuestionView(question: question, style: style)
                    }
                    if let response = details.response, details.cardHasResponse {
                        last(response, hasLabel: true)
                    }
                case .approval(let label, let text):
                    VStack(alignment: .leading, spacing: style.points(4)) {
                        if let label { Text(label).foregroundStyle(SoftLook.second.color) }
                        code(text)
                    }
                case .error(let text): Prose(text, label: "Error", panel: style.metrics)
                case nil:
                    if let tool = details.tool { code(tool) }
                    if let response = details.response {
                        // The turn that runs now hasn't said anything yet.
                        let isBefore = row?.activity.state == .working
                        last(
                            response, hasLabel: isBefore || details.isResponseOlder,
                            isQuiet: isBefore)
                    }
                }
            }
        }
        .foregroundStyle(SoftLook.strong.color)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, style.points(Self.indent)).padding(.trailing, style.points(Self.side))
        .padding(.top, style.points(9))
    }

    // The label says how old it is, so it only shows when nothing else does.
    private func last(
        _ response: ResponseText, hasLabel: Bool, isQuiet: Bool = false
    ) -> some View {
        VStack(alignment: .leading, spacing: style.points(4)) {
            if hasLabel {
                let age = response.at.map { ActivityWords.length($0, model.nowMilliseconds) }
                Text(verbatim: ["Last response", age].compactMap(\.self).joined(separator: ", "))
                    .foregroundStyle(SoftLook.second.color)
            }
            ResponseView(response: response, style: style, isQuiet: isQuiet) { model.open(spot) }
                .equatable()
        }
    }

    private func code(_ text: String) -> some View {
        Text(verbatim: text)
            .font(style.font(.code)).tracking(0)
            .lineHeight(.exact(points: style.points(18)))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, style.points(9)).padding(.vertical, style.points(6))
            .background(SoftLook.field.color)
            .overlay { Rectangle().strokeBorder(Look.hairline.color, lineWidth: style.points(1)) }
    }

    // A question in ordinary words can be answered here. One with choices is answered in the
    // session.
    private func asks(_ session: String, _ sendBox: SendBoxView) -> Bool {
        row?.activity.state == .question && sendBox.model.state(session).enabled
    }

    // MARK: - The buttons

    // The keys that show in the buttons.
    private enum Keys { case all, notBeside, none }

    // All of them fit without their keys, so none is ever cut off.
    private func buttons(_ details: SelectedItemDetails?) -> some View {
        ViewThatFits(in: .horizontal) {
            buttons(details, .all)
            buttons(details, .notBeside)
            buttons(details, .none)
        }
        .padding(.leading, style.points(Self.indent)).padding(.trailing, style.points(Self.side))
        .padding(.top, style.points(12)).padding(.bottom, style.points(13))
    }

    private func buttons(_ details: SelectedItemDetails?, _ keys: Keys) -> some View {
        func shown(_ key: String?) -> String? { keys == .none ? nil : key }
        return HStack(spacing: style.points(6)) {
            if let details {
                let main = details.main
                button(main.title, shown(main.key), isMain: true) {
                    item?.press(main, details.sessionId)
                    model.closeCard()
                }
                .disabled(main.reason != nil)
                .background(TipAnchor(text: main.reason ?? "", side: .top))
                // A session that isn't one of ours, or is parked, has no chat to put there.
                if main.action == .open {
                    let key = keys == .all ? model.shownKey(.openBeside) : nil
                    button(ActionID.openBeside.label, key) {
                        item?.press(.openBeside, details.sessionId)
                        model.closeCard()
                    }
                }
            } else if spot.session == nil {
                let key = KeySlot("open:key2").flatMap(model.shownKey)
                button("Open", shown(key), isMain: true) { model.open(spot) }
            }
            if let action = model.attentionAction(spot), action != .markUnread {
                button(action.label, shown(model.shownKey(.dismiss))) { model.mark(spot) }
            }
            Spacer(minLength: 0)
            if let waiting = model.tiles[.attention]?.spots, waiting.count > 1,
                waiting.contains(spot)
            {
                button("Next", shown(model.shownKey(.nextAlert))) { model.run(.nextAlert) }
            }
        }
    }

    private func button(
        _ title: String, _ key: String?, isMain: Bool = false,
        run: @escaping @MainActor () -> Void
    ) -> some View {
        Button(action: run) { KeyedLabel(text: title, key: key, style: style) }
            .buttonStyle(LookButtonStyle(style: style, main: isMain, small: true))
            .focusable(false)
    }
}

extension View {
    // What every card of an Overview has around it.
    func cardLook(_ style: PanelStyle, label: String) -> some View {
        font(style.font(.name)).tracking(style.points(Look.Role.name.tracking))
            .foregroundStyle(SoftLook.text.color)
            .background(SoftLook.band.color)
            .overlay {
                Rectangle().strokeBorder(Look.controlEdge.color, lineWidth: style.points(1))
                    .allowsHitTesting(false)
            }
            .clipped()
            .shadow(color: .black.opacity(0.67), radius: style.points(17), y: style.points(10))
            .accessibilityElement(children: .contain)
            .accessibilityLabel(label)
    }
}
