// What Selected Item, the details of an Overview and the card of a session show about it, as plain
// values (docs/behaviour/actions.md, "The Selected Item panel"). The views only lay them out, so
// the tests read these.
import BifrostKeyboard
import BifrostLook
import BifrostSessions

// The error under the header, or the notice in the tooltip of the info icon.
package struct StatusMark: Equatable {
    package var kind: StatusTexts.Kind
    package var text: String
}

// What's known about an agent besides its result: the label and the value.
package struct FactRow: Identifiable, Equatable, Sendable {
    package var label: String
    package var value: String
    package var id: String { label }

    package init(_ label: String, _ value: String) {
        self.label = label
        self.value = value
    }
}

// The two lines under the header, and the one about its folder. What isn't known isn't there.
package struct Facts: Equatable {
    package var project: String?
    // The tooltip of the project.
    package var folder: String?
    package var branch: String?
    // The model, the priority, the cost and the start.
    package var more: [String] = []
    // The other sessions that work in the same folder.
    package var sharing: String?
}

// The context in the header: the fill from 0 to 100, its colour (the band of the shown percent)
// and the percent.
package struct ContextBar: Equatable {
    package var fill: Double
    package var colour: TokenColour
    package var text: String
}

// A button in the header or in the card. The key is the one that does the same from the list.
package struct HeaderButton: Equatable, Identifiable {
    package var action: ActionID
    package var title: String
    package var key: String?
    // Why it's off, or nil while it's on.
    package var reason: String?
    package var id: ActionID { action }
}

// What the session waits for, or what went wrong.
package enum PromptCard: Equatable {
    case questions([SessionQuestion])
    // The command, the file or the tool, with a label over it when an agent asks.
    case approval(label: String?, text: String)
    case error(String)

    // nil when only the wait is known, or when several calls wait and nothing says which one it's
    // about. The state and the send box say enough then.
    package static func of(_ activity: SessionActivity) -> PromptCard? {
        if activity.state == .error { return activity.problem.map(PromptCard.error) }
        guard activity.state == .question || activity.state == .approval else { return nil }
        switch activity.request {
        case .questions(let questions) where !questions.isEmpty: return .questions(questions)
        case .approval(let subject, let agent):
            let kind =
                switch subject {
                case .command: "Command"
                case .file: "File"
                case .tool: "Tool"
                }
            return .approval(label: agent.map { "\(kind), from \($0)" }, text: subject.text)
        case .questions, .several, nil: return nil
        }
    }
}

// The last response, as far as Bifrost keeps it.
package struct ResponseText: Equatable {
    package var text: String
    // Another time is another response.
    package var at: Int?
    package var isCut: Bool
}

package struct SelectedItemDetails: Equatable {
    package var sessionId: String
    // The name, the sign and the age, from the same values as the tile.
    package var line: OverviewLine
    package var nameTip: String
    // The state in a word or a few, and when nothing has been heard for a while, how long.
    package var state: String
    package var quiet: ActivityWords.Piece?
    package var status: StatusMark?
    package var main: HeaderButton
    // Interrupt while the session works, or Hand over once its context is nearly full.
    package var next: HeaderButton?
    // nil while the percent isn't known.
    package var context: ContextBar?
    package var card: PromptCard?
    // What runs now.
    package var tool: String?
    package var response: ResponseText?
    // The response is older than what the state says.
    package var isResponseOlder: Bool
    package var facts: Facts
    package var activity: ActivityPart

    // The card shows the response. A question in ordinary words is the end of one, so the rest of
    // it is there with that, and nothing else that asks has it.
    package var cardHasResponse: Bool {
        switch card {
        case nil: true
        case .questions(let questions): questions.allSatisfy(\.choices.isEmpty)
        case .approval, .error: false
        }
    }

    // The details of the row at the time now, with the context of the runner and the texts of the
    // status. key gives the key of a slot as it shows, and sharing has the names of the other
    // sessions in its folder.
    package static func of(
        _ row: SessionRow, _ ctx: ActionContext, status texts: StatusTexts, now: Int,
        key: (KeySlot) -> String? = { _ in nil }, sharing: [String] = [],
        activity: ActivityPart = ActivityPart()
    ) -> SelectedItemDetails {
        let doing = row.activity
        let words = ActivityWords.of(row, now: now)
        let isWorking = doing.state == .working
        let percent = row.usage?.contextPercent
        func age(_ since: Int?) -> String? { since.map { ActivityWords.length($0, now) } }
        return SelectedItemDetails(
            sessionId: row.sessionId, line: OverviewLine(row, now: now), nameTip: aliasTip(row),
            state: words.state, quiet: isWorking && doing.tool == nil ? words.rest.last : nil,
            status: texts.kind.map { StatusMark(kind: $0, text: texts.text) },
            main: main(row, ctx, key), next: next(row, ctx, key),
            context: percent.map {
                ContextBar(
                    fill: OverviewFormat.barFill($0),
                    colour: bandColour(OverviewFormat.shownContextBand($0)),
                    text: OverviewFormat.percent($0))
            },
            card: .of(doing), tool: isWorking ? doing.tool?.text : nil,
            response: doing.lastResponse.map {
                ResponseText(text: $0, at: doing.respondedAt, isCut: doing.isResponseCut)
            },
            isResponseOlder: doing.respondedAt != nil && age(doing.respondedAt) != age(doing.since),
            facts: facts(row, now: now, sharing: sharing), activity: activity)
    }

    // MARK: - The buttons

    private static func main(
        _ row: SessionRow, _ ctx: ActionContext, _ key: (KeySlot) -> String?
    ) -> HeaderButton {
        func shown(_ slot: String) -> String? { KeySlot(slot).flatMap(key) }
        return switch ActionModel.rowClass(row) {
        case .parked: button(.resume, row, ctx, shown("resume:mod"))
        case .external: button(.openInTerminal, row, ctx, shown("open-in-terminal:key"))
        case .owned: button(.open, row, ctx, shown("open:key2") ?? shown("open:key"))
        }
    }

    private static func next(
        _ row: SessionRow, _ ctx: ActionContext, _ key: (KeySlot) -> String?
    ) -> HeaderButton? {
        guard ActionModel.rowClass(row) == .owned else { return nil }
        if row.state == .working || row.activity.state == .waitingForAgents {
            return button(.interrupt, row, ctx, KeySlot("interrupt:key").flatMap(key))
        }
        let handOver = button(.handOver, row, ctx, nil)
        return ActionModel.handOverWarning(row) && handOver.reason == nil ? handOver : nil
    }

    private static func button(
        _ action: ActionID, _ row: SessionRow, _ ctx: ActionContext, _ key: String?
    ) -> HeaderButton {
        let state = ActionModel.state(action, row, ctx)
        return HeaderButton(
            action: action, title: action.label, key: key,
            reason: state.enabled ? nil : state.reason)
    }

    // MARK: - The facts

    private static func facts(_ row: SessionRow, now: Int, sharing: [String]) -> Facts {
        func known(_ text: String?) -> String? { text?.isEmpty == false ? text : nil }
        return Facts(
            project: known(OverviewFormat.projectName(row.cwd)), folder: known(row.cwd),
            branch: known(row.branch),
            more: [
                known(row.model), row.priority.map { "Priority \($0.rawValue)" },
                known(OverviewFormat.cost(row.usage?.costUsd)),
                row.startedAt > 0 ? "Started \(TimeText.when(row.startedAt, now: now))" : nil,
            ].compactMap(\.self),
            sharing: sharing.isEmpty ? nil : "Same folder as \(sharing.joined(separator: ", "))")
    }

    // The fill colour of each band of the context bar, and the strong text colour with no band.
    package static func bandColour(_ band: ContextBand?) -> TokenColour {
        switch band {
        case .low: ThemeTokens.ctxLow
        case .mid: ThemeTokens.ctxMid
        case .high: ThemeTokens.ctxHigh
        case nil: ThemeTokens.textStrong
        }
    }
}

package enum SelectedItemContent: Equatable {
    // No selected row: the notice and the error of the actions show as lines.
    case none(notice: String?, error: String?)
    case details(SelectedItemDetails)
}
