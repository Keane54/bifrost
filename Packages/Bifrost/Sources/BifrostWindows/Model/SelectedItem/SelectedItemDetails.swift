// What Selected Item and the Overview's details show about a session, as plain values
// (docs/behaviour/actions.md, "The Selected Item panel"). The view only lays them out, so the tests
// read these.
import BifrostKeyboard
import BifrostLook
import BifrostSessions

// The error under the header, or the notice in the tooltip of the info icon.
package struct StatusMark: Equatable {
    package var kind: StatusTexts.Kind
    package var text: String
}

// One row of the Info tab: the label, the value ("-" for no value) and the tooltip of the value.
package struct FactRow: Identifiable, Equatable {
    package var label: String
    package var value: String
    package var tip: String?
    package var colour: TokenColour?
    // A second line in amber: the other sessions in the same folder.
    package var warning: String?
    package var id: String { label }
}

// The context in the header: the fill from 0 to 100, its colour (the band of the shown percent)
// and the percent.
package struct ContextBar: Equatable {
    package var fill: Double
    package var colour: TokenColour
    package var text: String
}

// The line under the name: the state, and how long it's been going.
package struct StateLine: Equatable {
    package var words: ActivityWords
    // What runs, which is cut when there isn't room for it, and its time, which never is.
    package var tool: String?
    package var toolTime: ActivityWords.Piece?
    // The age of the state while no tool has a time of its own.
    package var age: String?
}

// A button in the header. The key is the one that does the same from the list.
package struct HeaderButton: Equatable, Identifiable {
    package var action: ActionID
    package var title: String
    package var key: String?
    // Why it's off, or nil while it's on.
    package var reason: String?
    package var id: ActionID { action }
}

// What the session waits for, or what went wrong. It's under the header.
package enum PromptCard: Equatable {
    case questions([SessionQuestion])
    // The label over the command, the file or the tool, and its text.
    case approval(label: String, text: String)
    case error(String)

    // nil when only the wait is known, or when several calls wait and nothing says which one it's
    // about. The state and the send box say enough then.
    package static func of(_ activity: SessionActivity) -> PromptCard? {
        if activity.state == .error { return activity.problem.map(PromptCard.error) }
        guard activity.state == .question || activity.state == .approval else { return nil }
        switch activity.request {
        case .questions(let questions) where !questions.isEmpty: return .questions(questions)
        case .approval(let subject, let agent):
            let from = agent.map { ", from \($0)" } ?? ""
            switch subject {
            case .command(let text): return .approval(label: "Command" + from, text: text)
            case .file(let text): return .approval(label: "File" + from, text: text)
            case .tool(let text): return .approval(label: "Tool" + from, text: text)
            }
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

package enum SelectedItemTab: CaseIterable {
    case response, activity, info

    package var title: String {
        switch self {
        case .response: "Last response"
        case .activity: "Activity"
        case .info: "Info"
        }
    }
}

package struct SelectedItemDetails: Equatable {
    package var sessionId: String
    package var name: String
    package var nameTip: String
    package var state: StateLine
    // Dismissed, so what it says is grey until something new comes in.
    package var isDismissed: Bool
    // Dismiss, Restore or Mark as read, whichever fits the state. Mark as unread is only in the
    // menu, as nothing here asks for it.
    package var mark: ActionID?
    package var status: StatusMark?
    package var main: HeaderButton
    // Interrupt while the session works, or Hand over once its context is nearly full.
    package var next: HeaderButton?
    // nil while the percent isn't known.
    package var context: ContextBar?
    package var card: PromptCard?
    package var response: ResponseText?
    // How old the response is, when that's not what the state says.
    package var responseAge: String?
    package var activity: ActivityPart
    package var facts: [FactRow]

    // The details of the row at the time now, with the context of the runner and the texts of the
    // status. key gives the key of a slot as it shows, and sharing has the names of the other
    // sessions in its folder.
    package static func of(
        _ row: SessionRow, _ ctx: ActionContext, status texts: StatusTexts, now: Int,
        key: (KeySlot) -> String? = { _ in nil }, sharing: [String] = [],
        activity: ActivityPart = ActivityPart()
    ) -> SelectedItemDetails {
        let (doing, state) = (row.activity, stateLine(row, now: now))
        let percent = row.usage?.contextPercent
        let age = doing.respondedAt.map { ActivityWords.length($0, now) }
        return SelectedItemDetails(
            sessionId: row.sessionId, name: row.name, nameTip: aliasTip(row), state: state,
            isDismissed: row.isDismissed,
            mark: row.attentionAction == .markUnread ? nil : row.attentionAction,
            status: texts.kind.map { StatusMark(kind: $0, text: texts.text) },
            main: main(row, ctx, key), next: next(row, ctx, key),
            context: percent.map {
                ContextBar(
                    fill: OverviewFormat.barFill($0),
                    colour: bandColour(OverviewFormat.shownContextBand($0)),
                    text: OverviewFormat.percent($0))
            },
            card: .of(doing),
            response: doing.lastResponse.map {
                ResponseText(text: $0, at: doing.respondedAt, isCut: doing.isResponseCut)
            },
            responseAge: age == state.age ? nil : age, activity: activity,
            facts: facts(row, now: now, sharing: sharing))
    }

    // The tab that shows: the chosen one, or the first one that has something.
    package func tab(_ chosen: SelectedItemTab) -> SelectedItemTab {
        has(chosen) ? chosen : SelectedItemTab.allCases.first(where: has) ?? .info
    }

    package func has(_ tab: SelectedItemTab) -> Bool {
        switch tab {
        case .response: response != nil
        case .activity: !activity.isEmpty
        case .info: true
        }
    }

    // MARK: - The header

    private static func stateLine(_ row: SessionRow, now: Int) -> StateLine {
        let activity = row.activity
        let words = ActivityWords.of(row, now: now)
        if activity.state == .working, let time = words.rest.last {
            return StateLine(words: words, tool: activity.tool?.text, toolTime: time)
        }
        return StateLine(words: words, age: activity.since.map { ActivityWords.length($0, now) })
    }

    private static func main(
        _ row: SessionRow, _ ctx: ActionContext, _ key: (KeySlot) -> String?
    ) -> HeaderButton {
        func shown(_ slot: String) -> String? { KeySlot(slot).flatMap(key) }
        switch ActionModel.rowClass(row) {
        case .parked: return button(.resume, row, ctx, shown("resume:mod"))
        case .external: return button(.openInTerminal, row, ctx, shown("open-in-terminal:key"))
        case .owned:
            let isChoice =
                if case .questions(let questions)? = PromptCard.of(row.activity) {
                    questions.contains { !$0.choices.isEmpty }
                } else { false }
            return button(
                .open, title: isChoice ? "Answer" : nil, row, ctx,
                shown("open:key2") ?? shown("open:key"))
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
        _ action: ActionID, title: String? = nil, _ row: SessionRow, _ ctx: ActionContext,
        _ key: String?
    ) -> HeaderButton {
        let state = ActionModel.state(action, row, ctx)
        return HeaderButton(
            action: action, title: title ?? action.label, key: key,
            reason: state.enabled ? nil : state.reason)
    }

    // MARK: - Info

    private static func facts(_ row: SessionRow, now: Int, sharing: [String]) -> [FactRow] {
        var facts = [
            FactRow(
                label: "Project", value: orDash(OverviewFormat.projectLabel(row.cwd)),
                tip: row.cwd.isEmpty ? nil : row.cwd),
            FactRow(
                label: "Branch", value: orDash(row.branch),
                warning: sharing.isEmpty
                    ? nil : "Same folder as \(sharing.joined(separator: ", "))"),
        ]
        if row.kind == .external {
            let app = row.terminalApp.flatMap { $0.isEmpty ? nil : " (\($0))" } ?? ""
            facts.append(FactRow(label: "Kind", value: "External" + app))
        }
        facts += [
            FactRow(
                label: "Priority", value: orDash(row.priority.map { "\($0.rawValue)" }),
                colour: row.priority.map { ThemeTokens.priority($0.rawValue) }),
            FactRow(label: "Model", value: orDash(row.model)),
            FactRow(label: "Cost", value: orDash(OverviewFormat.cost(row.usage?.costUsd))),
            FactRow(
                label: "Started",
                value: row.startedAt > 0 ? TimeText.when(row.startedAt, now: now) : "-"),
        ]
        return facts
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

    // An empty value shows "-".
    private static func orDash(_ text: String?) -> String {
        guard let text, !text.isEmpty else { return "-" }
        return text
    }
}

package enum SelectedItemContent: Equatable {
    // No selected row: the notice and the error of the actions show as lines.
    case none(notice: String?, error: String?)
    case details(SelectedItemDetails)
}
