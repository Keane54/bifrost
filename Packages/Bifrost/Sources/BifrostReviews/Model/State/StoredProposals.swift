// What a stored question asks of the user (docs/behaviour/reviews.md, "The state"). A round turns a
// needs-you item into a proposal where it can: a change Bifrost holds back under a local ref, an
// edit to the PR's ticket, a reply held for the user to check, or a pick between a few options.
// Only what it can't propose anything for stays a plain question. Question keeps one of these in
// its ask field, and the read is strict, so a damaged ask refuses the whole question.
import BifrostFoundation
import Foundation

// The field of a ticket that an edit changes.
package enum TicketField: String, CaseIterable, Sendable {
    case criteria, description, title
}

// One option of a choices card, a short label in the user's voice, and a line on what it means when
// the label doesn't say it all. Exactly one option of a card is suggested. File: {label, detail,
// suggested}, with detail only when there is one and suggested only when true. 2.0 and older skip
// the detail.
package struct Choice: Sendable, Equatable {
    package static let maxLabel = 100
    package static let maxDetail = 160

    package var label: String
    package var detail: String?
    package var suggested: Bool

    package init(label: String, detail: String? = nil, suggested: Bool) {
        self.label = label
        self.detail = detail
        self.suggested = suggested
    }

    init?(stored value: JSONValue) {
        guard let fields = value.object, let label = text(fields["label"], Self.maxLabel),
            let suggested = flag(fields["suggested"])
        else { return nil }
        // It's only there to read, so a damaged one costs nothing but itself.
        self.init(
            label: label, detail: text(fields["detail"], Self.maxDetail), suggested: suggested)
    }

    var stored: JSONValue {
        var fields: [String: JSONValue] = ["label": .string(label)]
        if let detail { fields["detail"] = .string(detail) }
        if suggested { fields["suggested"] = true }
        return .object(fields)
    }
}

// The size of a diff: the files it changes and the lines it adds and removes.
package struct DiffStat: Sendable, Equatable {
    package var files: Int
    package var added: Int
    package var removed: Int

    package init(files: Int, added: Int, removed: Int) {
        self.files = files
        self.added = added
        self.removed = removed
    }

    init?(stored value: JSONValue) {
        guard let fields = value.object, let files = count(fields["files"]),
            let added = count(fields["added"]), let removed = count(fields["removed"])
        else { return nil }
        self.init(files: files, added: added, removed: removed)
    }

    var stored: JSONValue {
        ["files": .int(files), "added": .int(added), "removed": .int(removed)]
    }
}

// A change a round made for an item that Bifrost holds back: a commit of only its paths on top of
// base, kept unpushed under the PR's held ref (HeldRef) until the user applies it. When two items
// need the same file one held change covers both, and owner is the item whose result made it. The
// stat comes from the raw diff, so it's there even when the patch is too large to show. File:
// owner, sha, base, message, paths and stat.
package struct HeldChange: Sendable, Equatable {
    package var owner: NodeID
    package var commit: CommitID
    package var base: CommitID
    package var message: String
    package var paths: [String]
    package var stat: DiffStat

    package init(
        owner: NodeID, commit: CommitID, base: CommitID, message: String, paths: [String],
        stat: DiffStat
    ) {
        self.owner = owner
        self.commit = commit
        self.base = base
        self.message = message
        self.paths = paths
        self.stat = stat
    }

    // True when a path is a GitHub workflow or action, which only a held commit can hold and only
    // a login with the workflow scope can push.
    package var touchesWorkflow: Bool {
        paths.contains { CommitFileRule.pathRefusal($0) == .workflow }
    }

    // The longest message: a session's longest, with room for the trailer Bifrost adds with "Add
    // an AI co-author line to commits" on, so a held change never drops on its next load.
    package static let maxMessage = RequestResult.maxMessage + Attribution.trailerRoom

    init?(stored fields: [String: JSONValue]) {
        guard let owner = fields["owner"]?.nodeID, let commit = fields["sha"]?.commitID,
            let base = fields["base"]?.commitID,
            let message = text(fields["message"], Self.maxMessage),
            let items = fields["paths"]?.array, (1...RequestResult.maxPaths).contains(items.count),
            let stat = fields["stat"].flatMap(DiffStat.init(stored:))
        else { return nil }
        let paths = items.compactMap(\.string).filter { !$0.isEmpty }
        guard paths.count == items.count else { return nil }
        self.init(
            owner: owner, commit: commit, base: base, message: message, paths: paths, stat: stat)
    }

    var stored: [String: JSONValue] {
        [
            "owner": .string(owner.text), "sha": .string(commit.hex), "base": .string(base.hex),
            "message": .string(message), "paths": .array(paths.map(JSONValue.string)),
            "stat": stat.stored,
        ]
    }
}

// The whole text of the ticket field now and after the edit, which Bifrost works out with the
// board after the round, since the session can't read the ticket. File: {current, new}.
package struct TicketTexts: Sendable, Equatable {
    package static let maxText = 10_000

    package var current: String
    package var new: String

    package init(current: String, new: String) {
        self.current = current
        self.new = new
    }

    init?(stored value: JSONValue) {
        guard let fields = value.object, let current = text(fields["current"], Self.maxText),
            let new = text(fields["new"], Self.maxText)
        else { return nil }
        self.init(current: current, new: new)
    }

    var stored: JSONValue {
        ["current": .string(current), "new": .string(new)]
    }
}

// An edit to a field of the PR's ticket: the ticket's key, the field, a short description of the
// edit and the reply to post once it's made. texts stays nil until Bifrost has the full texts from
// the board, and prepareFailed is true when it couldn't get them, with tooLong when another try
// wouldn't help. doubtful is true after an Apply that may have written something Bifrost couldn't
// confirm: it never writes that edit again, and only the reply is left to send. File: key, field,
// change, reply, texts when there are some, and prepareFailed, tooLong and doubtful only when true.
package struct TicketEdit: Sendable, Equatable {
    package static let maxKey = 40
    package static let maxChange = 300

    package var key: String
    package var field: TicketField
    package var change: String
    package var reply: String
    package var texts: TicketTexts?
    package var prepareFailed: Bool
    package var tooLong = false
    package var doubtful = false

    package init(
        key: String, field: TicketField, change: String, reply: String,
        texts: TicketTexts? = nil, prepareFailed: Bool = false
    ) {
        self.key = key
        self.field = field
        self.change = change
        self.reply = reply
        self.texts = texts
        self.prepareFailed = prepareFailed
    }

    init?(stored fields: [String: JSONValue]) {
        guard let key = text(fields["key"], Self.maxKey),
            let field = fields["field"]?.string.flatMap(TicketField.init(rawValue:)),
            let change = text(fields["change"], Self.maxChange),
            let reply = text(fields["reply"], RequestResult.maxReply),
            let prepareFailed = flag(fields["prepareFailed"]),
            let tooLong = flag(fields["tooLong"]), let doubtful = flag(fields["doubtful"])
        else { return nil }
        var texts: TicketTexts?
        if let stored = fields["texts"], stored != .null {
            guard let read = TicketTexts(stored: stored) else { return nil }
            texts = read
        }
        self.init(
            key: key, field: field, change: change, reply: reply, texts: texts,
            prepareFailed: prepareFailed)
        self.tooLong = tooLong
        self.doubtful = doubtful
    }

    var stored: [String: JSONValue] {
        var fields: [String: JSONValue] = [
            "key": .string(key), "field": .string(field.rawValue), "change": .string(change),
            "reply": .string(reply),
        ]
        if let texts { fields["texts"] = texts.stored }
        if prepareFailed { fields["prepareFailed"] = true }
        if tooLong { fields["tooLong"] = true }
        if doubtful { fields["doubtful"] = true }
        return fields
    }
}

// Why an ask is a plain question with nothing to apply. File: reason.
package enum QuestionReason: String, Sendable {
    // A question from before proposals, an entry with only its text. The card shows that text as
    // the summary, with the "Your answer" placeholder.
    case asked
    // The session's own plain question. It only asks one now for a comment that wants it to break
    // its rules, such as reading outside the folder or sending data, so every new one is stored
    // this way.
    case offLimits = "off-limits"
    // A ticket edit for a key that isn't one of the PR's, so the ticket needs updating by hand.
    case unrelatedTicket = "unrelated-ticket"
}

// What a stored question asks of the user. File: an object whose kind names the case, with the
// fields of that case next to it.
package enum Ask: Sendable, Equatable {
    case question(QuestionReason)
    case change(HeldChange)
    case ticket(TicketEdit)
    // A reply held for the user to check before Bifrost posts it.
    case reply(String)
    // Two to four options, exactly one of them suggested.
    case choices([Choice])

    package static let choiceCounts = 2...4

    // True for every kind but a plain question. The row counts these as proposals.
    package var isProposal: Bool {
        if case .question = self { false } else { true }
    }

    // The words that are posted with it, which can be yours instead of the agent's. A change has
    // Bifrost's own.
    package var reply: String? {
        get {
            switch self {
            case .reply(let text): text
            case .ticket(let edit): edit.reply
            case .change, .question, .choices: nil
            }
        }
        set {
            guard let newValue else { return }
            switch self {
            case .reply: self = .reply(newValue)
            case .ticket(var edit):
                edit.reply = newValue
                self = .ticket(edit)
            case .change, .question, .choices: break
            }
        }
    }

    // True for one that only waits for an answer, and has nothing to apply yet.
    package var onlyAsks: Bool {
        switch self {
        case .question, .choices: true
        case .change, .ticket, .reply: false
        }
    }

    private enum Kind: String {
        case question, change, ticket, reply, choices
    }

    init?(stored value: JSONValue) {
        guard let fields = value.object,
            let kind = fields["kind"]?.string.flatMap(Kind.init(rawValue:))
        else { return nil }
        switch kind {
        case .question:
            guard let reason = fields["reason"]?.string.flatMap(QuestionReason.init(rawValue:))
            else { return nil }
            self = .question(reason)
        case .change:
            guard let change = HeldChange(stored: fields) else { return nil }
            self = .change(change)
        case .ticket:
            guard let edit = TicketEdit(stored: fields) else { return nil }
            self = .ticket(edit)
        case .reply:
            guard let reply = text(fields["text"], RequestResult.maxReply) else { return nil }
            self = .reply(reply)
        case .choices:
            guard let items = fields["choices"]?.array, Self.choiceCounts.contains(items.count)
            else { return nil }
            let choices = items.compactMap(Choice.init(stored:))
            guard choices.count == items.count, choices.count(where: \.suggested) == 1 else {
                return nil
            }
            self = .choices(choices)
        }
    }

    var stored: JSONValue {
        var fields: [String: JSONValue]
        let kind: Kind
        switch self {
        case .question(let reason):
            kind = .question
            fields = ["reason": .string(reason.rawValue)]
        case .change(let change):
            kind = .change
            fields = change.stored
        case .ticket(let edit):
            kind = .ticket
            fields = edit.stored
        case .reply(let reply):
            kind = .reply
            fields = ["text": .string(reply)]
        case .choices(let choices):
            kind = .choices
            fields = ["choices": .array(choices.map(\.stored))]
        }
        fields["kind"] = .string(kind.rawValue)
        return .object(fields)
    }
}

// A text of at most limit UTF-16 units, as the file's other limits count them.
private func text(_ value: JSONValue?, _ limit: Int) -> String? {
    guard let text = value?.string, text.utf16.count <= limit else { return nil }
    return text
}

// A flag that's only in the file while it's true, so a missing one or null is false. A value of
// any other form gives nil.
private func flag(_ value: JSONValue?) -> Bool? {
    switch value {
    case nil, .null?: false
    case .bool(let flag)?: flag
    default: nil
    }
}

// A count of the stat: a whole number that isn't negative.
private func count(_ value: JSONValue?) -> Int? {
    guard let number = value?.wholeNumber, number >= 0 else { return nil }
    return number
}
