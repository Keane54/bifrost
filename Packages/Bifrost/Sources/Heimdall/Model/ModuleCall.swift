import BifrostModuleHostCore
import BifrostSessions

// A call a module made, once its name and args have passed the caps. parse is the only way in
// from the wire: a name Bifrost doesn't know is unknown-call, and args of any other shape,
// unknown keys included, are bad-input, so an author's typo fails rather than doing something
// close to what they meant.
package enum ModuleCall: Sendable, Equatable {
    case storageGet(key: String)
    // A null value removes the key.
    case storageSet(key: String, value: WireValue)
    case notify(title: String, body: String)
    case sessionsList
    case usageGet
    case serviceStatusGet
    case job(JobRequest)
    case discuss(DiscussRequest)
    // The Slack calls, each for the channels the user chose for the module. Every id is checked
    // against Slack's own form here, so a direct message's id is bad-input and never gets as far
    // as the check that the channel was chosen.
    case slackChannels
    case slackHistory(channel: String, limit: Int)
    case slackThread(channel: String, ts: String)
    case slackUser(id: String)

    // The wire names. A name matches byte for byte rather than with String's ==, which treats
    // canonically equivalent text as equal, so only the exact name is a call.
    enum Name: String, CaseIterable {
        case storageGet = "storage.get"
        case storageSet = "storage.set"
        case notify
        case sessionsList = "sessions.list"
        case usageGet = "usage.get"
        case serviceStatusGet = "serviceStatus.get"
        case job = "llm.job"
        case discuss = "discuss.request"
        case slackChannels = "slack.channels"
        case slackHistory = "slack.history"
        case slackThread = "slack.thread"
        case slackUser = "slack.user"

        init?(exactly name: String) {
            guard let match = Self.allCases.first(where: { isExactly($0.rawValue, name) })
            else { return nil }
            self = match
        }

        // Storage needs no permission, as a module only ever reaches its own.
        var permission: ModulePermission? {
            switch self {
            case .storageGet, .storageSet: nil
            case .notify: .notify
            case .sessionsList: .readSessions
            case .usageGet: .readUsage
            case .serviceStatusGet: .readServiceStatus
            case .job: .jobs
            case .discuss: .discuss
            case .slackChannels, .slackHistory, .slackThread, .slackUser: .slackRead
            }
        }
    }

    // The Slack channel the call reads, which the router checks the user chose for the module
    // before anything else happens to the call.
    package var channel: String? {
        switch self {
        case .slackHistory(let channel, _), .slackThread(let channel, _): channel
        default: nil
        }
    }

    // The permission a call needs: nil for a name Bifrost doesn't know, and .some(nil) for a call
    // that needs none.
    package static func permission(forName name: String) -> ModulePermission?? {
        Name(exactly: name).map(\.permission)
    }

    package static func parse(name: String, args: WireValue, limits: CallLimits)
        -> Result<ModuleCall, CallRefusal>
    {
        guard let name = Name(exactly: name) else { return .failure(.unknownCall) }
        guard let call = call(name, args: args, limits: limits) else {
            return .failure(.badInput)
        }
        return .success(call)
    }

    private static func call(_ name: Name, args: WireValue, limits: CallLimits) -> ModuleCall? {
        switch name {
        case .storageGet:
            guard let fields = objectFields(args, only: ["key"]),
                let key = storageKey(fields["key"], limits: limits)
            else { return nil }
            return .storageGet(key: key)
        case .storageSet:
            guard let fields = objectFields(args, only: ["key", "value"]),
                let key = storageKey(fields["key"], limits: limits), let value = fields["value"]
            else { return nil }
            return .storageSet(key: key, value: value)
        case .notify:
            guard let fields = objectFields(args, only: ["title", "body"]),
                let title = callText(fields["title"], 1...limits.notifyTitle),
                let body = callText(
                    fields["body"] ?? .string(""), 0...limits.notifyBody, allowing: ["\n"])
            else { return nil }
            return .notify(title: title, body: body)
        case .sessionsList:
            return objectFields(args, only: []).map { _ in ModuleCall.sessionsList }
        case .usageGet:
            return objectFields(args, only: []).map { _ in ModuleCall.usageGet }
        case .serviceStatusGet:
            return objectFields(args, only: []).map { _ in ModuleCall.serviceStatusGet }
        case .job:
            guard let fields = objectFields(args, only: ["prompt", "input", "json"]) else {
                return nil
            }
            return jobRequest(fields, limits: limits).map(ModuleCall.job)
        case .discuss:
            guard let fields = objectFields(args, only: ["title", "cards"]) else { return nil }
            return DiscussRequest.parse(
                title: fields["title"], cards: fields["cards"], limits: limits
            ).map(ModuleCall.discuss)
        case .slackChannels:
            return objectFields(args, only: []).map { _ in ModuleCall.slackChannels }
        case .slackHistory:
            guard let fields = objectFields(args, only: ["channel", "limit"]),
                let channel = slackID(fields["channel"], SlackIDs.isChannel)
            else { return nil }
            var limit = limits.slackHistoryDefault
            if let value = fields["limit"] {
                guard case .number(let number) = value, isWhole(number, in: limits.slackHistory)
                else { return nil }
                limit = Int(number)
            }
            return .slackHistory(channel: channel, limit: limit)
        case .slackThread:
            guard let fields = objectFields(args, only: ["channel", "ts"]),
                let channel = slackID(fields["channel"], SlackIDs.isChannel),
                let ts = slackID(fields["ts"], SlackIDs.isTimestamp)
            else { return nil }
            return .slackThread(channel: channel, ts: ts)
        case .slackUser:
            guard let fields = objectFields(args, only: ["id"]),
                let id = slackID(fields["id"], SlackIDs.isUser)
            else { return nil }
            return .slackUser(id: id)
        }
    }

    // The string when it's an id of the form the check takes.
    private static func slackID(_ value: WireValue?, _ isValid: (String) -> Bool) -> String? {
        guard case .string(let id)? = value, isValid(id) else { return nil }
        return id
    }

    // True for a key storage.set would take, which a sample file's storage has to keep to.
    static func isStorageKey(_ key: String, limits: CallLimits) -> Bool {
        storageKey(.string(key), limits: limits) != nil
    }

    // A storage key holds only a-z, 0-9, ".", "_" and "-", so it reads the same in a log line, a
    // file and the module's own code.
    private static func storageKey(_ value: WireValue?, limits: CallLimits) -> String? {
        guard case .string(let key)? = value, limits.storageKey.contains(key.utf16.count),
            key.unicodeScalars.allSatisfy(isKeyScalar)
        else { return nil }
        return key
    }

    private static func isBlank(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.isWhitespace || scalar.properties.isDefaultIgnorableCodePoint
    }

    private static func isKeyScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "a"..."z", "0"..."9", ".", "_", "-": true
        default: false
        }
    }

    // Job text is the one text that's cleaned rather than refused, as a prompt and its input
    // often come from pasted text, and nothing Bifrost shows the user reads it. The blank check
    // and the caps read the cleaned text, and a prompt is blank when it holds nothing but white
    // space and characters that show nothing, the joiners and variation selectors the clean keeps
    // among them.
    private static func jobRequest(_ fields: [String: WireValue], limits: CallLimits)
        -> JobRequest?
    {
        guard case .string(let given)? = fields["prompt"] else { return nil }
        let prompt = cleanText(given, lines: true)
        guard !prompt.unicodeScalars.allSatisfy(isBlank), prompt.utf16.count <= limits.jobPrompt
        else { return nil }
        var input = ""
        if let value = fields["input"] {
            guard case .string(let given) = value else { return nil }
            input = cleanText(given, lines: true)
        }
        guard input.utf16.count <= limits.jobInput else { return nil }
        var json = false
        if let value = fields["json"] {
            guard case .bool(let flag) = value else { return nil }
            json = flag
        }
        return JobRequest(prompt: prompt, input: input, json: json)
    }
}

// A module job as the module asked for it, with its text already cleaned. json asks for one JSON
// value back rather than text.
package struct JobRequest: Sendable, Equatable {
    package let prompt: String
    package let input: String
    package let json: Bool
}

// What a module asks Discuss to show: a title and the cards the user can copy from. The call and
// the DiscussButton block's cards prop both come through parse and cards, and nothing else builds
// a request or a card outside the tests, so the card rules live in one place.
package struct DiscussRequest: Sendable, Equatable {
    package let title: String
    package let cards: [DiscussCard]

    // A title on one line, and cards as cards(_:limits:) takes them.
    package static func parse(title: WireValue?, cards: WireValue?, limits: CallLimits)
        -> DiscussRequest?
    {
        guard let title = callText(title, 1...limits.discussTitle),
            let cards = Self.cards(cards, limits: limits)
        else { return nil }
        return DiscussRequest(title: title, cards: cards)
    }

    // No cards when they're left out, otherwise an array of up to discussCards objects that each
    // hold exactly a label on one line and a text where LF and tab can go, neither empty and each
    // within its cap. Anything else, null included, is nil.
    package static func cards(_ value: WireValue?, limits: CallLimits) -> [DiscussCard]? {
        guard let value else { return [] }
        guard case .array(let items) = value, items.count <= limits.discussCards else {
            return nil
        }
        var cards: [DiscussCard] = []
        for item in items {
            guard let fields = objectFields(item, only: ["label", "text"]),
                let label = callText(fields["label"], 1...limits.discussLabel),
                let text = callText(fields["text"], 1...limits.discussText, allowing: ["\n", "\t"])
            else { return nil }
            cards.append(DiscussCard(label: label, text: text))
        }
        return cards
    }
}

// One card of a Discuss request. The user can copy from it, but it never goes with their prompt.
package struct DiscussCard: Sendable, Equatable {
    package let label: String
    package let text: String
}

// The object's fields when every key is one of these, matched byte for byte. A key Bifrost
// doesn't know refuses the object rather than being skipped, so a misspelt optional key fails
// instead of quietly doing nothing, and a call can never name its own module.
private func objectFields(_ value: WireValue, only keys: [String]) -> [String: WireValue]? {
    guard case .object(let fields) = value,
        fields.keys.allSatisfy({ key in keys.contains { isExactly($0, key) } })
    else { return nil }
    return fields
}

// The string when it holds a number of UTF-16 units in the range, no unsafe character
// (isUnsafeInText) apart from the ones allowed and no character piled with combining marks.
// Text outside a job is refused rather than cleaned, so what Bifrost shows is exactly what the
// module sent.
private func callText(
    _ value: WireValue?, _ units: ClosedRange<Int>, allowing allowed: Set<Unicode.Scalar> = []
) -> String? {
    guard case .string(let text)? = value, units.contains(text.utf16.count),
        !text.unicodeScalars.contains(where: { isUnsafeInText($0) && !allowed.contains($0) }),
        !hasStackedMarks(text)
    else { return nil }
    return text
}

// The most combining marks (Mn and Me) one character can carry in a text a module gives Bifrost
// to show: its manifest's name, panel titles and reasons, and a call's titles, labels and card
// texts. Real text stacks two or three on a letter at most, while a pile of them hangs far
// enough below the line to paint over the next one.
let maxMarksPerCharacter = 4

// True when a character of the text carries more than maxMarksPerCharacter combining marks.
func hasStackedMarks(_ text: String) -> Bool {
    text.contains { character in
        character.unicodeScalars.count { scalar in
            let category = scalar.properties.generalCategory
            return category == .nonspacingMark || category == .enclosingMark
        } > maxMarksPerCharacter
    }
}

private func isExactly(_ name: String, _ given: String) -> Bool {
    name.utf8.elementsEqual(given.utf8)
}
