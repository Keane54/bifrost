// What Selected Item and the Overview's details show about a session, as plain values
// (docs/behaviour/actions.md, "The Selected Item panel"). The view only lays them out, so the tests
// read these.
import BifrostLook
import BifrostSessions

// The error under the name line, or the notice in the tooltip of the info icon.
package struct StatusMark: Equatable {
    package var kind: StatusTexts.Kind
    package var text: String
}

// One row of the facts: the label, the value ("-" for no value) and the tooltip of the value.
package struct FactRow: Identifiable, Equatable {
    package var label: String
    package var value: String
    package var tip: String?
    package var colour: TokenColour?
    // A second line in amber: the other sessions in the same folder.
    package var warning: String?
    package var id: String { label }
}

// The context bar of the Context row: the fill from 0 to 100, its colour (the band of the shown
// percent, or the strong text colour with no band) and the text after it.
package struct ContextBar: Equatable {
    package var fill: Double
    package var colour: TokenColour
    package var text: String
}

// The line under the name: the state in words, how long it's been going, and the tool that has run
// for a while on a line of its own.
package struct StateLine: Equatable {
    package var words: ActivityWords
    package var time: String?
    package var lastTool: String?
}

// The box with what the session waits for, and the button that takes you there.
package struct PromptBox: Equatable {
    package enum Ask: Equatable {
        case questions([SessionQuestion])
        // The label over the command, the file or the tool, and its text.
        case approval(label: String, text: String)
        // Several calls wait, and nothing says which one it's about.
        case several
    }

    package struct Way: Equatable {
        package var action: ActionID
        package var label: String
    }

    package static let unknownText = "Open the session to respond."

    // nil when only the wait is known. The state line says that already.
    package var ask: Ask?
    // nil when the session can't be opened from here.
    package var way: Way?

    // The box for a session that waits, or nil. An external session has no chat here, so its button
    // goes to its terminal.
    package static func of(_ row: SessionRow, _ ctx: ActionContext) -> PromptBox? {
        // A red box can be there with no state, when nobody can say what the prompt is about.
        let state = row.activity.state
        guard state == .question || state == .approval || (state == nil && row.alert.blocksPrompt)
        else { return nil }
        let ask = ask(row.activity.request)
        let isQuestion = row.activity.state == .question
        let ways = [
            Way(action: .open, label: isQuestion ? "Open and answer" : "Open"),
            Way(action: .openInTerminal, label: ActionID.openInTerminal.label),
        ]
        let way = ways.first { ActionModel.state($0.action, row, ctx).enabled }
        return ask == nil && way == nil ? nil : PromptBox(ask: ask, way: way)
    }

    private static func ask(_ request: SessionRequest?) -> Ask? {
        switch request {
        case .questions(let questions) where !questions.isEmpty: return .questions(questions)
        case .approval(let subject, let agent):
            let from = agent.map { ", from \($0)" } ?? ""
            switch subject {
            case .command(let text): return .approval(label: "Command" + from, text: text)
            case .file(let text): return .approval(label: "File" + from, text: text)
            case .tool(let text): return .approval(label: "Tool" + from, text: text)
            }
        case .several: return .several
        case .questions, nil: return nil
        }
    }
}

// What the session said last, or what went wrong.
package struct LastWords: Equatable {
    package var heading: String
    package var text: String

    static func of(_ activity: SessionActivity) -> LastWords? {
        switch activity.state {
        case .question, .approval: nil
        case .error where activity.problem != nil:
            activity.problem.map { LastWords(heading: "Error", text: $0) }
        default: activity.lastResponse.map { LastWords(heading: "Last response", text: $0) }
        }
    }
}

package struct SelectedItemDetails: Equatable {
    package var sessionId: String
    package var icon: SessionIconLook
    package var name: String
    package var nameTip: String
    package var state: StateLine
    package var status: StatusMark?
    package var buttons: [ActionButtonItem]
    package var prompt: PromptBox?
    package var last: LastWords?
    package var agents: AgentsSection?
    package var facts: [FactRow]
    package var context: ContextBar

    // The details of the row at the time now, with the context of the runner and the texts of the
    // status. appIcon is the icon of the app that shows the row, when it has one, and sharing has
    // the names of the other sessions in its folder.
    package static func of(
        _ row: SessionRow, _ ctx: ActionContext, status texts: StatusTexts, appIcon: AppIcon?,
        rowFlash: Bool, now: Int, sharing: [String] = [], agents: AgentsSection? = nil
    ) -> SelectedItemDetails {
        let watch: ActionID = row.watch == nil ? .watchAdd : .watchRemove
        let actions = ActionModel.selectedItemActions(chatOpen: ctx.chatOpen) + [watch]
        let percent = row.usage?.contextPercent
        let shown = OverviewFormat.percent(percent)
        return SelectedItemDetails(
            sessionId: row.sessionId,
            icon: SessionIconLook(row: row, appIcon: appIcon, rowFlash: rowFlash),
            name: row.name, nameTip: aliasTip(row), state: stateLine(row, now: now),
            status: texts.kind.map { StatusMark(kind: $0, text: texts.text) },
            buttons: actions.compactMap { ActionButtonItem.of($0, row, ctx) },
            prompt: .of(row, ctx), last: .of(row.activity), agents: agents,
            facts: facts(row, now: now, sharing: sharing),
            context: ContextBar(
                fill: OverviewFormat.barFill(percent),
                colour: bandColour(OverviewFormat.shownContextBand(percent)), text: orDash(shown)))
    }

    private static func stateLine(_ row: SessionRow, now: Int) -> StateLine {
        let activity = row.activity
        let words = ActivityWords.of(row, now: now)
        let isWorking = activity.state == .working && activity.lastActivityAt != nil
        let tool = isWorking ? activity.tool : nil
        return StateLine(
            words: words,
            // The tool's own time is in the words, so the time of the whole turn says so.
            time: activity.since.map { since in
                ActivityWords.length(since, now) + (tool == nil ? "" : " total")
            },
            lastTool: tool.flatMap { now - $0.since >= ActivityWords.quiet ? $0.text : nil })
    }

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
        if !row.activity.background.isEmpty {
            let commands = row.activity.background.joined(separator: "\n")
            facts.append(FactRow(label: "Background", value: commands, tip: commands))
        }
        if row.kind == .external {
            let app = row.terminalApp.flatMap { $0.isEmpty ? nil : " (\($0))" } ?? ""
            facts.append(FactRow(label: "Kind", value: "External" + app))
        }
        facts += [
            FactRow(
                label: "Priority", value: orDash(row.priority.map { "\($0.rawValue)" }),
                colour: row.priority.map { ThemeTokens.priority($0.rawValue) }),
            FactRow(label: "Model", value: orDash(row.model), tip: row.model),
            FactRow(label: contextLabel, value: ""),
            FactRow(label: "Cost", value: orDash(OverviewFormat.cost(row.usage?.costUsd))),
            FactRow(
                label: "Started",
                value: row.startedAt > 0 ? TimeText.when(row.startedAt, now: now) : "-"),
        ]
        return facts
    }

    // The view draws the bar in this row.
    package static let contextLabel = "Context"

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
