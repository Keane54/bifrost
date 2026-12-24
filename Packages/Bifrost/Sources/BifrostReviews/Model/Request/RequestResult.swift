// The result file of a request round, result-<round ID>.json (docs/behaviour/reviews.md, "Request
// rounds", and skills/bifrost-resolve-comments/bifrost-mode.md, "The result file"). The session
// writes it after it read the comments of the PR, so Bifrost trusts none of it. The check is
// strict: one failed rule refuses the whole file, and Bifrost then commits nothing and posts
// nothing. A refusal names a known field or a limit only; it never holds text from the file,
// because the row shows it and the log keeps it.
import BifrostFoundation
import Foundation

// The result of the checks of the repository that the session ran on the final files.
package enum ChecksState: String, Sendable, Equatable {
    // A check failed, and the reason is not the sandbox.
    case failed
    // No check failed, but a check couldn't run or failed only because of the sandbox. The fix
    // still goes: CI runs the checks on GitHub after the push.
    case blocked
    case passed
    // The session ran no check.
    case none
}

// What Claude decided for one item.
package enum ItemOutcome: Sendable, Equatable {
    // Claude changed the code. by is an earlier commit of the PR that already did the fix; nil is
    // the fix commit of the round.
    case fixed(by: CommitID?)
    // The code needs no change: the reply in the voice of the user.
    case noFix(reply: String)
    // Nothing to post: an approval, a "thanks", a note to another person.
    case noAction
    // A plain question for the user, which the session only asks for a comment that wants it to
    // break its rules. Bifrost posts nothing for the item.
    case needsYou(question: String)
    // Something ready or suggested for the user to apply. Bifrost posts nothing for it either.
    case proposal(ProposalPlan)
}

// A proposal of a needs-you item: what the reviewer wants, one line on what's ready or suggested
// and why, and the one kind.
package struct ProposalPlan: Sendable, Equatable {
    package var summary: String
    package var line: String
    package var kind: ProposalKind
    // What the outgoing check found in it, which keeps it out of Apply all.
    package var mayHold: OutgoingCheck.Hit?

    package init(
        summary: String, line: String, kind: ProposalKind, mayHold: OutgoingCheck.Hit? = nil
    ) {
        self.summary = summary
        self.line = line
        self.kind = kind
        self.mayHold = mayHold
    }
}

package enum ProposalKind: Sendable, Equatable {
    // A change the session made in the worktree that Bifrost holds back, with the commit's rules.
    case change(CommitPlan)
    // The change of another item of the round covers this one too.
    case sameChange(as: NodeID)
    case ticket(TicketPlan)
    // A reply held for the user to check before Bifrost posts it.
    case reply(String)
    case choices([Choice])
}

// An edit to the PR's ticket as the session describes it, since it can't read the ticket: the
// key, the field, a short description of the edit, and the reply to post once it's made.
package struct TicketPlan: Sendable, Equatable {
    package var key: String
    package var field: TicketField
    package var change: String
    package var reply: String

    package init(key: String, field: TicketField, change: String, reply: String) {
        self.key = key
        self.field = field
        self.change = change
        self.reply = reply
    }
}

package struct ItemResult: Sendable, Equatable {
    package var id: NodeID
    package var outcome: ItemOutcome

    package init(id: NodeID, outcome: ItemOutcome) {
        self.id = id
        self.outcome = outcome
    }
}

// The fix commit of the round: its message and the paths of the worktree, each one time.
package struct CommitPlan: Sendable, Equatable {
    package var message: String
    package var paths: [String]

    package init(message: String, paths: [String]) {
        self.message = message
        self.paths = paths
    }
}

// What a good result file holds: only the known fields, so nothing else from the file goes
// further. Each item of the round has one result, in the order of the file.
package struct RequestOutcome: Sendable, Equatable {
    package var items: [ItemResult]
    package var commit: CommitPlan?
    package var checks: ChecksState

    package init(items: [ItemResult], commit: CommitPlan?, checks: ChecksState) {
        self.items = items
        self.commit = commit
        self.checks = checks
    }

    // The results whose outcome is a fix by the commit of the round.
    package var fixedByRound: [NodeID] {
        items.compactMap { if case .fixed(nil) = $0.outcome { $0.id } else { nil } }
    }

    // The outcome with each commit message as Bifrost commits it, the fix's and each held
    // change's: the session's AI credit out, then the trailer of the co-author when there is one
    // (Attribution.commitMessage).
    package func credited(_ coAuthor: CoAuthor?) -> RequestOutcome {
        var outcome = self
        if let commit {
            outcome.commit?.message = Attribution.commitMessage(commit.message, coAuthor: coAuthor)
        }
        outcome.items = items.map { item in
            guard case .proposal(var plan) = item.outcome, case .change(var change) = plan.kind
            else { return item }
            change.message = Attribution.commitMessage(change.message, coAuthor: coAuthor)
            plan.kind = .change(change)
            return ItemResult(id: item.id, outcome: .proposal(plan))
        }
        return outcome
    }

    // The outcome with each text that the outgoing check stopped held for the user instead of sent
    // (docs/behaviour/reviews.md, "The check on what goes out"). commit: what the check found in
    // the fix, its message or the lines it adds. The first item the fix handles holds the change
    // and the others share it, so one Apply sends it for all of them.
    package func holding(_ commitHit: OutgoingCheck.Hit?, _ check: OutgoingCheck)
        -> RequestOutcome
    {
        var outcome = self
        var owner: NodeID?
        outcome.items = items.map { item in
            let plan: ProposalPlan
            switch item.outcome {
            case .noFix(let reply):
                guard let hit = check.hit(reply) else { return item }
                plan = ProposalPlan(
                    summary: ProposalTexts.checkedReply, line: ProposalTexts.checkFirst(hit),
                    kind: .reply(reply), mayHold: hit)
            case .fixed(nil):
                guard let commitHit, let commit else { return item }
                plan = ProposalPlan(
                    summary: ProposalTexts.checkedFix, line: ProposalTexts.checkFirst(commitHit),
                    kind: owner.map { .sameChange(as: $0) } ?? .change(commit), mayHold: commitHit)
                owner = owner ?? item.id
            case .proposal(var held):
                switch held.kind {
                case .reply(let reply):
                    guard let hit = check.hit(reply) else { return item }
                    held.line = (ProposalTexts.checkFirst(hit) + " " + held.line)
                        .cut(utf16: RequestResult.maxLine)
                    held.mayHold = hit
                case .ticket(let ticket):
                    held.mayHold = check.hit(ticket.reply) ?? check.hit(ticket.change)
                case .change, .sameChange, .choices: return item
                }
                plan = held
            case .fixed, .noAction, .needsYou:
                return item
            }
            return ItemResult(id: item.id, outcome: .proposal(plan))
        }
        if commitHit != nil { outcome.commit = nil }
        return outcome
    }

    // The outcome with the round's fix held for the user instead of pushed: the first item it fixes
    // holds it, and the others share it. The first line of its message says what it is, since a fix
    // has no summary of its own, and line says why it waits.
    package func holdingFix(_ line: String) -> RequestOutcome {
        guard let commit, let owner = fixedByRound.first else { return self }
        var outcome = self
        outcome.commit = nil
        let subject = commit.message.split(separator: "\n").first.map(String.init) ?? ""
        outcome.items = items.map { item in
            guard case .fixed(nil) = item.outcome else { return item }
            let kind: ProposalKind = item.id == owner ? .change(commit) : .sameChange(as: owner)
            return ItemResult(
                id: item.id,
                outcome: .proposal(ProposalPlan(summary: subject, line: line, kind: kind)))
        }
        return outcome
    }

    // The changes Bifrost holds for the round's proposals, in item order. A sameAs has none of
    // its own, since the change it names covers it.
    package var heldPlans: [HeldPlan] {
        items.compactMap { item in
            guard case .proposal(let plan) = item.outcome, case .change(let commit) = plan.kind
            else { return nil }
            return HeldPlan(owner: item.id, message: commit.message, paths: commit.paths)
        }
    }
}

package enum RequestResult {
    package static let version = 1
    package static let maxBytes = 1_048_576
    // The longest reply, first line of the commit message and commit message, in UTF-16 units.
    package static let maxReply = 4_000
    package static let maxSubject = 100
    package static let maxMessage = 4_000
    // The longest line of a proposal, in UTF-16 units. The summary has Question.maxText.
    package static let maxLine = 300
    // The most paths in the commit.
    package static let maxPaths = 200

    private static let order = ["version", "pr", "headSha", "round", "items", "commit", "checks"]
    // The fields each outcome can have next to id and outcome.
    private static let outcomeFields: [String: Set<String>] = [
        "fixed": ["by"], "no-fix": ["reply"], "no-action": [],
        "needs-you": ["question", "summary", "proposal", "change", "ticket", "reply", "choices"],
    ]
    private static let itemKeys: Set<String> = outcomeFields.values.reduce(["id", "outcome"]) {
        $0.union($1)
    }
    // The kinds of a proposal, in the order a refusal names them.
    private static let proposalKinds = ["change", "ticket", "reply", "choices"]
    private static let commitKeys = ["message", "paths"]
    private static let ticketKeys = ["key", "field", "change", "reply"]
    private static let choiceKeys: Set<String> = ["label", "detail", "suggested"]
    // Each form of a line break that Unicode knows.
    private static let lineBreaks: Set<Unicode.Scalar> = [
        "\n", "\r", "\u{0B}", "\u{0C}", "\u{85}", "\u{2028}", "\u{2029}",
    ]

    // Check the bytes of the file against the input of the round: the PR, the head, the token and
    // the items. changed holds the paths that changed in the worktree; with nil (the check at the
    // end of the turn, before Bifrost reads the worktree), the paths of the commit are not
    // compared with it.
    package static func check(
        _ data: Data, input: RequestInput, changed: Set<String>? = nil
    ) -> Result<RequestOutcome, ResultRefusal> {
        Result { () throws(ResultRefusal) in try outcome(data, input, changed) }
            .mapError { $0.of(data) }
    }

    private static func outcome(_ data: Data, _ input: RequestInput, _ changed: Set<String>?)
        throws(ResultRefusal) -> RequestOutcome
    {
        guard data.count <= maxBytes else {
            throw ResultRefusal("the result is larger than \(ReviewResult.count(maxBytes)) bytes")
        }
        // The error of the decoder can hold a part of the file, so it never shows.
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: data) else {
            throw ResultRefusal("the result is not valid JSON")
        }
        guard let fields = value.object else {
            throw ResultRefusal("the result is not a JSON object")
        }
        // The checks that couldn't run are for a note only (ChecksClaim), which reads them itself.
        if fields.keys.contains(where: { !order.contains($0) && $0 != ChecksClaim.field }) {
            throw ResultRefusal("an unknown field")
        }
        if let missing = order.first(where: { fields[$0] == nil }) {
            throw ResultRefusal("the \(missing) field is missing")
        }
        guard fields["version"]?.wholeNumber == version else {
            throw ResultRefusal("the version field is not 1")
        }
        guard fields["pr"]?.string == input.pr.text else {
            throw ResultRefusal("the pr field is not this pull request")
        }
        guard fields["headSha"]?.string == input.headSHA.hex else {
            throw ResultRefusal("the headSha field is not the head commit of the round")
        }
        guard fields["round"]?.string == input.round else {
            throw ResultRefusal("the round field is not this request round")
        }
        let results = try items(
            fields["items"], expected: input.itemIDs, mustPropose: input.mustPropose,
            changed: changed)
        let commit = try commitPlan(fields["commit"], changed: changed)
        guard let checks = fields["checks"]?.string.flatMap(ChecksState.init(rawValue:)) else {
            throw ResultRefusal("the checks field is not passed, failed, blocked or none")
        }
        try checkChanges(results, commit: commit)
        // Only a Fixed item with no by needs the commit of the round.
        let needsCommit = results.contains { $0.outcome == .fixed(by: nil) }
        if needsCommit && commit == nil { throw ResultRefusal("a Fixed item has no commit") }
        if !needsCommit && commit != nil { throw ResultRefusal("a commit with no Fixed item") }
        if checks == .failed && commit != nil {
            throw ResultRefusal("a commit with failed checks")
        }
        return RequestOutcome(items: results, commit: commit, checks: checks)
    }

    // One result for each item of the round, each one time. An item whose proposal the user
    // answered (mustPropose) stays a needs-you item, since the user still applies what comes back.
    private static func items(
        _ value: JSONValue?, expected: [NodeID], mustPropose: Set<NodeID>, changed: Set<String>?
    ) throws(ResultRefusal) -> [ItemResult] {
        guard let list = value?.array else {
            throw ResultRefusal("the items field is not a list")
        }
        let wanted = Set(expected)
        var seen: Set<NodeID> = []
        var results: [ItemResult] = []
        for (index, item) in list.enumerated() {
            let n = index + 1
            let result = try self.item(item, number: n, expected: wanted, changed: changed)
            guard seen.insert(result.id).inserted else {
                throw ResultRefusal("a second result for one item")
            }
            switch result.outcome {
            case .needsYou, .proposal:
                break
            case .fixed, .noFix, .noAction:
                if mustPropose.contains(result.id) {
                    throw ResultRefusal("item \(n) answers a proposal, so its outcome is needs-you")
                }
            }
            results.append(result)
        }
        // Each ID in seen is an expected one, so a smaller set means a missing item.
        if seen.count < wanted.count { throw ResultRefusal("a missing item") }
        return results
    }

    private static func item(
        _ value: JSONValue, number n: Int, expected: Set<NodeID>, changed: Set<String>?
    ) throws(ResultRefusal) -> ItemResult {
        guard let fields = value.object else {
            throw ResultRefusal("item \(n) is not a JSON object")
        }
        if fields.keys.contains(where: { !itemKeys.contains($0) }) {
            throw ResultRefusal("an unknown field")
        }
        guard fields["id"] != nil else { throw ResultRefusal("item \(n) has no id field") }
        guard fields["outcome"] != nil else {
            throw ResultRefusal("item \(n) has no outcome field")
        }
        guard let id = fields["id"]?.string.flatMap(NodeID.init), expected.contains(id) else {
            throw ResultRefusal("an item that is not in the input")
        }
        guard let kind = fields["outcome"]?.string, let allowed = outcomeFields[kind] else {
            throw ResultRefusal(
                "the outcome of item \(n) is not fixed, no-fix, no-action or needs-you")
        }
        // The key is one of itemKeys here, so the text holds nothing from the file.
        if let other = fields.keys.sorted().first(where: {
            $0 != "id" && $0 != "outcome" && !allowed.contains($0)
        }) {
            throw ResultRefusal(
                "item \(n) has a \(other) field, which a \(kind) item does not have")
        }
        switch kind {
        case "no-action":
            return ItemResult(id: id, outcome: .noAction)
        case "fixed":
            guard let by = fields["by"] else { return ItemResult(id: id, outcome: .fixed(by: nil)) }
            guard let commit = by.string.flatMap(CommitID.init) else {
                throw ResultRefusal("the by field of item \(n) is not a full commit ID")
            }
            return ItemResult(id: id, outcome: .fixed(by: commit))
        case "no-fix":
            guard let reply = fields["reply"] else {
                throw ResultRefusal("item \(n) has no reply field")
            }
            let text = try self.text(reply, "the reply of item \(n)", maxReply)
            return ItemResult(id: id, outcome: .noFix(reply: text))
        default:
            return ItemResult(id: id, outcome: try needsYou(fields, n, changed: changed))
        }
    }

    // A needs-you item: a question on its own, or a proposal with its summary, its line and
    // exactly one kind.
    private static func needsYou(_ fields: [String: JSONValue], _ n: Int, changed: Set<String>?)
        throws(ResultRefusal) -> ItemOutcome
    {
        let kinds = proposalKinds.filter { fields[$0] != nil }
        if let question = fields["question"] {
            if let other = fields.keys.sorted().first(where: {
                $0 != "id" && $0 != "outcome" && $0 != "question"
            }) {
                throw ResultRefusal("item \(n) has a \(other) field next to its question")
            }
            let text = try self.text(question, "the question of item \(n)", Question.maxText)
            return .needsYou(question: text)
        }
        guard fields["summary"] != nil || fields["proposal"] != nil || !kinds.isEmpty else {
            throw ResultRefusal("item \(n) has no question field")
        }
        guard let summary = fields["summary"] else {
            throw ResultRefusal("item \(n) has no summary field")
        }
        guard let line = fields["proposal"] else {
            throw ResultRefusal("item \(n) has no proposal field")
        }
        guard let kind = kinds.first, let value = fields[kind] else {
            throw ResultRefusal("item \(n) has no change, ticket, reply or choices field")
        }
        guard kinds.count == 1 else {
            throw ResultRefusal("item \(n) has a \(kind) field and a \(kinds[1]) field")
        }
        let plan: ProposalKind
        switch kind {
        case "change": plan = try change(value, n, changed: changed)
        case "ticket": plan = .ticket(try ticket(value, n))
        case "reply": plan = .reply(try text(value, "the reply of item \(n)", maxReply))
        default: plan = .choices(try choices(value, n))
        }
        return .proposal(
            ProposalPlan(
                summary: try oneLine(summary, "the summary of item \(n)", Question.maxText),
                line: try oneLine(line, "the proposal of item \(n)", maxLine), kind: plan))
    }

    // A held change: its own message and paths under the commit's rules, or sameAs with the ID
    // of the item whose change covers this one too (checkChanges makes sure there is one).
    private static func change(_ value: JSONValue, _ n: Int, changed: Set<String>?)
        throws(ResultRefusal) -> ProposalKind
    {
        guard let fields = value.object else {
            throw ResultRefusal("the change of item \(n) is not a JSON object")
        }
        guard let same = fields["sameAs"] else {
            return .change(try plan(fields, changed: changed, PlanNames(change: n)))
        }
        if fields.count > 1 { throw ResultRefusal("an unknown field") }
        guard let id = same.string.flatMap(NodeID.init) else {
            throw ResultRefusal("the sameAs field of item \(n) is not an item ID")
        }
        return .sameChange(as: id)
    }

    // A ticket edit. Its key has the usual shape here; whether it's one of the PR's keys is the
    // round's check (ProposalRules), which never refuses the file.
    private static func ticket(_ value: JSONValue, _ n: Int) throws(ResultRefusal) -> TicketPlan {
        guard let fields = value.object else {
            throw ResultRefusal("the ticket of item \(n) is not a JSON object")
        }
        if fields.keys.contains(where: { !ticketKeys.contains($0) }) {
            throw ResultRefusal("an unknown field")
        }
        if let missing = ticketKeys.first(where: { fields[$0] == nil }) {
            throw ResultRefusal("the ticket of item \(n) has no \(missing) field")
        }
        guard let key = fields["key"]?.string, TicketKeys.isKey(key) else {
            throw ResultRefusal("the key of the ticket of item \(n) is not a ticket key")
        }
        guard let field = fields["field"]?.string.flatMap(TicketField.init(rawValue:)) else {
            throw ResultRefusal(
                "the field of the ticket of item \(n) is not criteria, description or title")
        }
        return TicketPlan(
            key: key, field: field,
            change: try oneLine(
                fields["change"] ?? .null, "the change of the ticket of item \(n)",
                TicketEdit.maxChange),
            reply: try text(
                fields["reply"] ?? .null, "the reply of the ticket of item \(n)", maxReply))
    }

    // Two to four options, each a short label with an optional line on what it means, exactly one
    // of them suggested.
    private static func choices(_ value: JSONValue, _ n: Int) throws(ResultRefusal) -> [Choice] {
        guard let list = value.array else {
            throw ResultRefusal("the choices field of item \(n) is not a list")
        }
        guard Ask.choiceCounts.contains(list.count) else {
            throw ResultRefusal("item \(n) does not have 2 to 4 choices")
        }
        var choices: [Choice] = []
        for (index, item) in list.enumerated() {
            let what = "choice \(index + 1) of item \(n)"
            guard let fields = item.object else {
                throw ResultRefusal("\(what) is not a JSON object")
            }
            if fields.keys.contains(where: { !choiceKeys.contains($0) }) {
                throw ResultRefusal("an unknown field")
            }
            guard let label = fields["label"] else {
                throw ResultRefusal("\(what) has no label field")
            }
            let suggested: Bool
            switch fields["suggested"] {
            case nil: suggested = false
            case .bool(let flag)?: suggested = flag
            default: throw ResultRefusal("the suggested field of \(what) is not true or false")
            }
            var choice = Choice(
                label: try oneLine(label, "the label of \(what)", Choice.maxLabel),
                suggested: suggested)
            if let detail = fields["detail"] {
                choice.detail = try oneLine(
                    detail, "the detail of \(what)", Choice.maxDetail)
            }
            choices.append(choice)
        }
        guard choices.count(where: \.suggested) == 1 else {
            throw ResultRefusal("item \(n) does not have exactly one suggested choice")
        }
        return choices
    }

    // The rules across the items: a sameAs names another item whose change has its own message
    // and paths, and no path is in two changes or in a change and the commit, so Bifrost can
    // commit each one apart.
    private static func checkChanges(_ results: [ItemResult], commit: CommitPlan?)
        throws(ResultRefusal)
    {
        let owners = Set(
            results.compactMap { result -> NodeID? in
                guard case .proposal(let plan) = result.outcome, case .change = plan.kind
                else { return nil }
                return result.id
            })
        var taken = Set(commit?.paths ?? [])
        for (index, result) in results.enumerated() {
            guard case .proposal(let plan) = result.outcome else { continue }
            let n = index + 1
            switch plan.kind {
            case .sameChange(let other):
                if other == result.id {
                    throw ResultRefusal("the sameAs field of item \(n) names its own item")
                }
                if !owners.contains(other) {
                    throw ResultRefusal("the sameAs field of item \(n) names no other change")
                }
            case .change(let change):
                for (number, path) in zip(1..., change.paths) where !taken.insert(path).inserted {
                    throw ResultRefusal(
                        "path \(number) of the change of item \(n) is in the commit or another "
                            + "change")
                }
            case .ticket, .reply, .choices:
                break
            }
        }
    }

    // A text the card shows on one line (a summary, a proposal's line, a ticket edit or a choice's
    // label): not blank, within the limit, with no line break of any form and no control or
    // text-direction character, a tab included.
    private static func oneLine(_ value: JSONValue, _ what: String, _ limit: Int)
        throws(ResultRefusal) -> String
    {
        guard let text = value.string else { throw ResultRefusal("\(what) is not text") }
        guard !text.trimmed().isEmpty else { throw ResultRefusal("\(what) is empty") }
        guard text.utf16.count <= limit else {
            throw ResultRefusal(
                "\(what) is longer than \(ReviewResult.count(limit)) characters")
        }
        guard !text.unicodeScalars.contains(where: lineBreaks.contains) else {
            throw ResultRefusal("\(what) has a line break")
        }
        guard !hasControl(text, tabs: false) else {
            throw ResultRefusal("\(what) has a control character")
        }
        return text
    }

    // A reply or a question: text that is not blank, within the limit, with no control or
    // text-direction character other than a line break or a tab. The session's AI credit goes
    // first (Attribution), so a reply never posts it.
    private static func text(_ value: JSONValue, _ what: String, _ limit: Int)
        throws(ResultRefusal) -> String
    {
        guard let text = value.string.map({ Attribution.strip($0) }) else {
            throw ResultRefusal("\(what) is not text")
        }
        guard !text.trimmed().isEmpty else { throw ResultRefusal("\(what) is empty") }
        guard text.utf16.count <= limit else {
            throw ResultRefusal(
                "\(what) is longer than \(ReviewResult.count(limit)) characters")
        }
        guard !hasControl(text, tabs: true) else {
            throw ResultRefusal("\(what) has a control character")
        }
        return text
    }

    // null, or an object with the message and the paths. The own request file of the user uses
    // the same rules (OwnRequestFile).
    package static func commitPlan(_ value: JSONValue?, changed: Set<String>?)
        throws(ResultRefusal) -> CommitPlan?
    {
        guard let value, value != .null else { return nil }
        guard let fields = value.object else {
            throw ResultRefusal("the commit field is not null or a JSON object")
        }
        return try plan(fields, changed: changed, PlanNames())
    }

    // How a refusal names the commit or a held change, and its message.
    private struct PlanNames {
        // "the commit" or "the change of item 3".
        var plan = "the commit"
        var message = "the commit message"

        init() {}

        init(change n: Int) {
            plan = "the change of item \(n)"
            message = "the message of \(plan)"
        }
    }

    // The message and the paths of the commit or of a held change.
    private static func plan(
        _ fields: [String: JSONValue], changed: Set<String>?, _ names: PlanNames
    ) throws(ResultRefusal) -> CommitPlan {
        let (plan, what) = (names.plan, names.message)
        if fields.keys.contains(where: { !commitKeys.contains($0) }) {
            throw ResultRefusal("an unknown field")
        }
        if let missing = commitKeys.first(where: { fields[$0] == nil }) {
            throw ResultRefusal("\(plan) has no \(missing) field")
        }
        // The session's AI credit goes before the checks, so the rules hold for what's committed.
        guard let message = fields["message"]?.string.map({ Attribution.strip($0) }) else {
            throw ResultRefusal("\(what) is not text")
        }
        let subject = message.split(separator: "\n", omittingEmptySubsequences: false).first ?? ""
        guard !subject.trimmed().isEmpty else {
            throw ResultRefusal("the first line of \(what) is empty")
        }
        guard subject.utf16.count <= maxSubject else {
            throw ResultRefusal(
                "the first line of \(what) is longer than "
                    + "\(ReviewResult.count(maxSubject)) characters")
        }
        guard message.utf16.count <= maxMessage else {
            throw ResultRefusal(
                "\(what) is longer than \(ReviewResult.count(maxMessage)) characters")
        }
        guard !hasControl(message, tabs: false) else {
            throw ResultRefusal("\(what) has a control character")
        }
        guard !asksToSkipCI(message) else {
            throw ResultRefusal("\(what) asks to skip CI")
        }
        guard let list = fields["paths"]?.array else {
            throw ResultRefusal("the paths field of \(plan) is not a list")
        }
        guard !list.isEmpty else { throw ResultRefusal("\(plan) has no paths") }
        guard list.count <= maxPaths else {
            throw ResultRefusal("\(plan) has more than \(ReviewResult.count(maxPaths)) paths")
        }
        var paths: [String] = []
        for (index, item) in list.enumerated() {
            let n = index + 1
            guard let path = item.string else {
                throw ResultRefusal("path \(n) of \(plan) is not text")
            }
            let parts = path.split(separator: "/", omittingEmptySubsequences: false)
            let dots = parts.contains { $0.isEmpty || $0 == "." || $0 == ".." }
            let control = path.unicodeScalars.contains(where: \.isControlOrDirection)
            if path.contains("\\") || dots || control {
                throw ResultRefusal("path \(n) of \(plan) is not a clean relative path")
            }
            // A file system that ignores case finds the .git folder also with another case.
            if parts.contains(where: { $0.lowercased() == ".git" }) {
                throw ResultRefusal("path \(n) of \(plan) is in a .git folder")
            }
            if let changed, !changed.contains(path) {
                throw ResultRefusal("path \(n) of \(plan) did not change")
            }
            if paths.contains(path) {
                throw ResultRefusal("path \(n) of \(plan) shows more than one time")
            }
            paths.append(path)
        }
        return CommitPlan(message: message, paths: paths)
    }

    // True when the text tells GitHub not to run CI or the checks for the commit: [skip ci],
    // [ci skip], [no ci], [skip actions], [actions skip] (with any white space inside the
    // brackets) or skip-checks: true, in any case. The session installs no package, so CI must
    // run on the pushed fix.
    package static func asksToSkipCI(_ message: String) -> Bool {
        let bracket = /\[\s*(?:skip\s+ci|ci\s+skip|no\s+ci|skip\s+actions|actions\s+skip)\s*\]/
        let checks = /skip-checks\s*:\s*true/
        return message.contains(bracket.ignoresCase()) || message.contains(checks.ignoresCase())
    }

    // True when the text has a control character or a text-direction character, other than a
    // line break, and other than a tab with tabs.
    private static func hasControl(_ text: String, tabs: Bool) -> Bool {
        text.unicodeScalars.contains {
            if $0 == "\n" || (tabs && $0 == "\t") { return false }
            return $0.isControlOrDirection
        }
    }
}
