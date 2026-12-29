// What a row of an Overview says, as plain values (docs/behaviour/overview.md, "A row").
// OverviewLineView draws it.
import BifrostFoundation
import BifrostSessions

package struct OverviewLine: Sendable, Equatable {
    // The sign at the left.
    package enum Sign: Sendable, Hashable {
        case state(ActivityWords.Sign)
        case newResponse, pulls
    }

    package enum Tone: Sendable, Equatable { case strong, text, faint }

    package var sign: Sign
    package var name: String
    package var nameTone: Tone = .text
    // Asks for the user, so its name stands out.
    package var isLoud = false
    // The user has dismissed it, so nothing in it is red.
    package var isDismissed = false
    package var project = ""
    // What it asks for, in a word or two: "Question", "Requires approval".
    package var state: String?
    // The question, the reason of an error, the tool, or how the last response starts.
    package var text = ""
    // The same for a narrow Overview, where a line has room for less.
    package var shortText = ""
    package var context: Int?
    package var age = ""
    package var watch: WatchColour?
    // The time its age counts from.
    package var since: Int?

    // MARK: - A session

    package init(_ row: SessionRow, now: Int) {
        let activity = row.activity
        let group = row.group
        let words = ActivityWords.of(row, now: now)
        name = withoutHiddenCharacters(row.name)
        project = OverviewFormat.projectName(row.cwd)
        sign = group == .newResponse ? .newResponse : .state(words.sign)
        isLoud = [.attention, .error, .newResponse].contains(group)
        nameTone = isLoud || group == .working ? .strong : group == .parked ? .faint : .text
        isDismissed = row.isDismissed
        watch = row.watch?.colour
        if row.state != .parked {
            context = row.usage?.contextPercent.flatMap(OverviewFormat.wholePercent)
        }
        // A working session says how long its tool has run, or else its turn.
        since = activity.tool?.since ?? activity.since ?? row.alert.since ?? row.lastActivity
        age = since.map { OverviewFormat.age($0, now: now) } ?? ""
        switch group {
        case .attention, .dismissed:
            state = words.state
            text = row.hasError ? activity.problem ?? "" : Self.request(activity.request)
            shortText = group == .attention ? text : ""
        case .error:
            text = activity.problem ?? ""
            shortText = text
        case .newResponse:
            text = Self.start(of: activity.lastResponse)
            shortText = text
        case .working:
            text = activity.tool?.text ?? words.state
            shortText = words.shortState ?? text
        case .idle, .parked:
            let stopped = activity.state == .interrupted ? words.state : nil
            text = stopped ?? Self.start(of: activity.lastResponse)
            shortText = stopped ?? project
        }
    }

    // The first question, or what a tool wants to use, with the agent that asks before it.
    private static func request(_ request: SessionRequest?) -> String {
        switch request {
        case .questions(let questions): return oneLine(questions.first?.text ?? "")
        case .approval(let subject, let agent):
            let text =
                switch subject {
                case .command(let text), .file(let text), .tool(let text): text
                }
            return oneLine(agent.map { "\($0): \(text)" } ?? text)
        case .several, nil: return ""
        }
    }

    // The first words of a response, without the marks of its Markdown. A line has no room for
    // more than these. A table says nothing in one line, so it's only there when there's nothing
    // else.
    private static func start(of response: String?) -> String {
        guard let response else { return "" }
        let lines = response.prefix(2000).split(whereSeparator: \.isNewline)
            .filter { !$0.hasPrefix("```") }
        var texts = lines.filter { !isTable($0) }.map(String.init)
        if texts.isEmpty {
            texts = lines.filter { $0.contains(where: \.isLetter) }
                .map { String($0).replacing("|", with: " ") }
        }
        let plain = texts.map { text in
            String(text.drop { "#>-* \t".contains($0) })
                .replacing("**", with: "").replacing("`", with: "")
        }
        return String(oneLine(plain.joined(separator: " ")).prefix(300))
    }

    private static func isTable(_ line: Substring) -> Bool {
        line.first { !$0.isWhitespace } == "|"
    }

    private static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    // MARK: - What else is in the list

    package init(_ start: StartingSession) {
        name = withoutHiddenCharacters(start.name)
        project = OverviewFormat.projectName(start.cwd)
        nameTone = .strong
        if let folder = start.refused {
            sign = .state(.asks)
            isLoud = true
            state = StartingSession.trustText
            text = folder.path
        } else {
            sign = .state(.working)
            text = StartingSession.startingText
        }
        shortText = text
    }

    package init(pulls: String, isDismissed: Bool) {
        sign = .pulls
        name = "Pull requests"
        nameTone = isDismissed ? .text : .strong
        isLoud = !isDismissed
        self.isDismissed = isDismissed
        text = pulls
        shortText = pulls
    }

    // MARK: -

    // All of it, for a screen reader.
    package var spoken: String {
        [
            name, state ?? (sign == .newResponse ? SessionGroup.newResponseState : nil), text,
            project,
            context.map { FixedTexts.context("\($0)%") }, age, watch == nil ? nil : "Watched",
        ]
        .compactMap(\.self).filter { !$0.isEmpty }.joined(separator: ", ")
    }
}
