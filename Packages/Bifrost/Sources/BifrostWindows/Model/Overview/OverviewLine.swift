// What a row of an Overview says, as plain values (docs/behaviour/overview.md, "A row").
// TileRowView draws it.
import BifrostFoundation
import BifrostSessions

package struct OverviewLine: Sendable, Equatable {
    // The sign at the left.
    package enum Sign: Sendable, Hashable {
        case state(ActivityWords.Sign)
        case newResponse
        case pulls(PullsWaiting.Need)
        // All that somebody dismissed.
        case dismissed
    }

    package var sign: Sign
    package var name: String
    // The user has dismissed it, so nothing in it is red.
    package var isDismissed = false
    package var project = ""
    // What it asks for, in a word or two: "Question", "Requires approval".
    package var state: String?
    // The question, the reason of an error, the tool, or how the last response starts. A wait
    // nobody knows more about has only its state here.
    package var text = ""
    // A command, a path or a tool, and not a sentence.
    package var isCode = false
    // The answers its question offers, when there's only one question.
    package var choices: [String] = []
    package var context: Int?
    // How long, or how many pull requests.
    package var age = ""
    // How long it's been in its state, for where the word of the state shows and not the tool.
    package var stateAge = ""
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
        isDismissed = row.isDismissed
        watch = row.watch?.colour
        if row.state != .parked {
            context = row.usage?.contextPercent.flatMap(OverviewFormat.wholePercent)
        }
        // A working session says how long its tool has run, or else its turn.
        since = activity.tool?.since ?? activity.since ?? row.alert.since ?? row.lastActivity
        age = since.map { OverviewFormat.age($0, now: now) } ?? ""
        stateAge = activity.since.map { OverviewFormat.age($0, now: now) } ?? age
        switch group {
        case .attention, .dismissed:
            state = words.state
            text = row.hasError ? activity.problem ?? "" : Self.request(activity.request)
            if text.isEmpty { text = words.state }
            if case .approval = activity.request { isCode = !row.hasError }
            if case .questions(let questions) = activity.request, questions.count == 1 {
                choices = questions[0].choices.map(Self.oneLine)
            }
        case .error: text = activity.problem ?? words.state
        case .newResponse: text = Self.start(of: activity.lastResponse)
        case .working:
            text = activity.tool?.text ?? words.state
            isCode = true
        case .idle, .parked:
            text = activity.state == .interrupted
                ? words.state : Self.start(of: activity.lastResponse)
        }
    }

    // The first question, or what a tool wants to use, with the agent that asks before it.
    private static func request(_ request: SessionRequest?) -> String {
        switch request {
        case .questions(let questions): return oneLine(questions.first?.text ?? "")
        case .approval(let subject, let agent):
            return oneLine(agent.map { "\($0): \(subject.text)" } ?? subject.text)
        case .several, nil: return ""
        }
    }

    // The first words of a response, without the marks of its Markdown. A line has no room for
    // more than these. A table says nothing in one line, so it's only there when there's nothing
    // else.
    static func start(of response: String?) -> String {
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

    // No tile has room for more than this, however wide it is.
    static func oneLine(_ text: String) -> String {
        text.prefix(2000).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    // MARK: - What else is in the tiles

    package init(_ start: StartingSession) {
        name = withoutHiddenCharacters(start.name)
        project = OverviewFormat.projectName(start.cwd)
        if let folder = start.refused {
            sign = .state(.asks)
            state = StartingSession.trustText
            text = folder.path
            isCode = true
        } else {
            sign = .state(.working)
            text = StartingSession.startingText
            isCode = true
        }
    }

    package init(_ need: PullsWaiting.Need, count: Int, isDismissed: Bool) {
        sign = .pulls(need)
        name = need.title
        age = "\(count)"
        self.isDismissed = isDismissed
    }

    // What a row of the tiles says, or nil for one that isn't there any more.
    package init?(
        _ spot: OverviewSpot, row: (String) -> SessionRow?, starting: [StartingSession],
        pulls: PullsWaiting?, arePullsDismissed: Bool, now: Int
    ) {
        let start: StartingSession?
        switch spot {
        case .row(let id):
            guard let row = row(id) else { return nil }
            self.init(row, now: now)
            return
        case .pulls(let need):
            guard let pulls else { return nil }
            self.init(need, count: pulls.count(need), isDismissed: arePullsDismissed)
            return
        case .trust: start = starting.first { $0.refused != nil }
        case .start(let id): start = starting.first { $0.id == id }
        }
        guard let start else { return nil }
        self.init(start)
    }

    // All of it, for a screen reader.
    package var spoken: String {
        [
            name, state ?? (sign == .newResponse ? SessionGroup.newResponseState : nil),
            text == state ? nil : text,
            choices.isEmpty ? nil : choices.joined(separator: ", "), project,
            context.map { FixedTexts.context("\($0)%") }, age, watch == nil ? nil : "Watched",
        ]
        .compactMap(\.self).filter { !$0.isEmpty }.joined(separator: ", ")
    }
}
