// The records of the automatic work on a PR of the user (docs/behaviour/reviews.md, "The state"):
// the attempt of the conflict round on one pair of a head and a base, and the budget, the key of
// the handled failure and the question of the CI rounds. The file of the Electron app does not
// have these records. A save writes a field only when it has a value. A record that Bifrost can't
// read in full reads in the direction that starts no more automatic work on the PR. The user can
// still start a round with a click.
import BifrostFoundation
import Foundation

// The end of the conflict attempt on one pair of a head and a base.
package enum ConflictOutcome: Sendable, Equatable {
    // The attempt runs, or a restart goes on with it.
    case working
    // The merge is ready on this Mac (ConflictMark.kept) and waits for your click. The text is why
    // Bifrost didn't push it by itself, and empty when it wasn't meant to.
    case resolved(String)
    // Bifrost pushed this merge commit.
    case pushed(CommitID)
    // The attempt failed, with the text that the row shows (ConflictFailure.message).
    case failed(String)
    // You discarded the merge.
    case discarded
}

// A finished merge that isn't on the branch, as far as Bifrost knows. Only your click pushes it,
// and only onto the head it was made on.
package struct KeptMerge: Sendable, Equatable {
    package var commit: CommitID
    // The files that had conflicts. Empty for one that an earlier version kept.
    package var files: [String]
    // The branch it merges into yours. nil for one that an earlier version kept.
    package var target: String?

    package init(commit: CommitID, files: [String] = [], target: String? = nil) {
        self.commit = commit
        self.files = files
        self.target = target
    }
}

// The conflict attempt of a PR. Bifrost tries one time for each pair of a head commit and a base
// commit. File: conflict, with head, base, at, outcome (working, resolved, pushed, failed or
// discarded), merge (only when pushed), reason (only when failed, or resolved with a reason), and
// kept, files and target (only while a finished merge waits for a click). 1.7.0 doesn't know
// resolved and discarded, reads both as a failure and starts nothing on that pair again.
package struct ConflictMark: StoredValue, Sendable, Equatable {
    package var head: CommitID
    package var base: CommitID
    package var at: Date
    package var outcome: ConflictOutcome
    // The finished merge that waits for a click.
    package var kept: KeptMerge?

    package init(
        head: CommitID, base: CommitID, at: Date, outcome: ConflictOutcome, kept: KeptMerge? = nil
    ) {
        self.head = head
        self.base = base
        self.at = at
        self.outcome = outcome
        self.kept = kept
    }

    // A mark keeps the pair that it tried, so no automatic round tries that pair again. A bad
    // time reads as the distant past. An unknown outcome, a pushed outcome with no merge commit
    // and a failed outcome with no reason read as a failure with no reason, and the row then
    // shows the tip of Resolve conflicts. So does a resolved one whose merge can't be read. Only a
    // mark with no head or no base goes.
    package init?(stored value: JSONValue, dropped: inout DroppedFields) {
        guard let object = StoredObject(value, place: "prs.conflict"),
            let head = object["head"]?.commitID, let base = object["base"]?.commitID
        else { return nil }
        let at = object["at"]?.time
        if at == nil { dropped.add(object.name("at")) }
        let kept = object.read("kept", &dropped, \.commitID).map {
            KeptMerge(
                commit: $0, files: object.list("files", &dropped, \.string),
                target: object.read("target", &dropped, \.string))
        }
        let outcome: ConflictOutcome? =
            switch object["outcome"]?.string {
            case "working"?: .working
            case "resolved"?: kept.map { _ in .resolved(object["reason"]?.string ?? "") }
            case "discarded"?: .discarded
            case "pushed"?: object["merge"]?.commitID.map { .pushed($0) }
            case "failed"?: object["reason"]?.string.map { .failed($0) }
            default: nil
            }
        if outcome == nil { dropped.add(object.name("outcome")) }
        self.init(
            head: head, base: base, at: at ?? .distantPast, outcome: outcome ?? .failed(""),
            kept: kept)
    }

    package var stored: JSONValue {
        var fields: [String: JSONValue] = [
            "head": .string(head.hex), "base": .string(base.hex), "at": .time(at),
        ]
        switch outcome {
        case .working:
            fields["outcome"] = "working"
        case .resolved(let reason):
            fields["outcome"] = "resolved"
            if !reason.isEmpty { fields["reason"] = .string(reason) }
        case .pushed(let merge):
            fields["outcome"] = "pushed"
            fields["merge"] = .string(merge.hex)
        case .failed(let reason):
            fields["outcome"] = "failed"
            fields["reason"] = .string(reason)
        case .discarded:
            fields["outcome"] = "discarded"
        }
        if let kept {
            fields["kept"] = .string(kept.commit.hex)
            if !kept.files.isEmpty { fields["files"] = .array(kept.files.map(JSONValue.string)) }
            if let target = kept.target { fields["target"] = .string(target) }
        }
        return .object(fields)
    }

    // True when the mark is for the head and the base of the PR in the poll.
    package func matches(_ pr: PullRequest) -> Bool {
        head.hex == pr.headSHA && base.hex == pr.baseSHA
    }

    // The finished merge that still fits the PR: it's on this head, and the PR still goes into the
    // branch that was merged.
    package func merge(for pr: PullRequest) -> KeptMerge? {
        guard let kept, head.hex == pr.headSHA, kept.target ?? pr.baseRef == pr.baseRef else {
            return nil
        }
        return kept
    }

    // True when the mark stops an automatic round on the PR and gives its row the reason: it's for
    // this pair, or Bifrost already made a merge for this head. Whatever the base branch does, a
    // kept one waits for a click, a pushed one that isn't on the branch now may have been taken
    // off on purpose, and one you discarded isn't made again until the branch has a new commit.
    package func holds(_ pr: PullRequest) -> Bool {
        if matches(pr) || merge(for: pr) != nil { return true }
        return switch outcome {
        case .pushed, .discarded: head.hex == pr.headSHA
        case .working, .resolved, .failed: false
        }
    }
}

// The question of the CI rounds: the text, the head commit and the names of
// the failed jobs that it is about. Claude asks it, or Bifrost asks it when the limits are
// reached or a CI round fails. File: question of the CI mark, with text, head, jobs, at, byClaude
// (only when true), answer (only when the user answered) and fix (only while git can't read it).
package struct CIQuestion: StoredValue, Sendable, Equatable {
    // A question that the user answered, and the answer.
    package struct Answered: Sendable, Equatable {
        package var text: String
        package var byClaude: Bool
        package var answer: String

        package init(text: String, byClaude: Bool, answer: String) {
            self.text = text
            self.byClaude = byClaude
            self.answer = answer
        }
    }

    // The most names of failed jobs that a question keeps. The first stay.
    package static let maxJobs = 5

    // At most Question.maxText UTF-16 units: a longer text is cut, so the file reads back.
    package var text: String {
        didSet { text = text.cut(utf16: Question.maxText) }
    }
    package var head: CommitID
    package var jobs: [String] {
        didSet { if jobs.count > Self.maxJobs { jobs = Array(jobs.prefix(Self.maxJobs)) } }
    }
    package var at: Date
    // True when Claude asked the question, false when Bifrost asked it.
    package var byClaude: Bool
    // The answer of the user, at most Question.maxAnswer UTF-16 units (a longer answer is cut).
    // nil until the user answers.
    package var answer: String? {
        didSet { answer = answer?.cut(utf16: Question.maxAnswer) }
    }
    // The finished fix that git couldn't read when Bifrost started, so no card could hold it. Each
    // poll tries again while the question has no answer.
    package var fix: CommitID?
    // What can help after a failure that no hint for the agent changes (CIStop.step), so the card
    // has Try again or nothing in place of the text box. nil for a question. File: step, only when
    // there's one. An older Bifrost skips it and shows the box.
    package var step: NextStep?
    // The question that the failed or stopped round took with its answer, so what the user typed
    // isn't lost: with step, Try again hands it to the agent (triedAgain), else the box starts with
    // it (ProposalsFlow.drafts). File: answered, only when there's one. An older
    // Bifrost skips it.
    package var answered: Answered?

    package init(
        text: String, head: CommitID, jobs: [String], at: Date, byClaude: Bool,
        answer: String? = nil, fix: CommitID? = nil, step: NextStep? = nil,
        answered: Answered? = nil
    ) {
        self.text = text.cut(utf16: Question.maxText)
        self.head = head
        self.jobs = Array(jobs.prefix(Self.maxJobs))
        self.at = at
        self.byClaude = byClaude
        self.answer = answer?.cut(utf16: Question.maxAnswer)
        self.fix = fix
        self.step = step
        self.answered = answered
    }

    // What a round on the head took from the question, or nil with no answer.
    package func taken(on head: CommitID) -> Answered? {
        guard self.head == head, let answer else { return nil }
        return Answered(text: text, byClaude: byClaude, answer: answer)
    }

    // What Try again puts in place of the question: the one that the failed round took, with its
    // answer, or nothing.
    package var triedAgain: CIQuestion? {
        answered.map {
            CIQuestion(
                text: $0.text, head: head, jobs: jobs, at: at, byClaude: $0.byClaude,
                answer: $0.answer)
        }
    }

    // A text over its limit, or an answer of the wrong form, refuses the question, as for the
    // questions on comments. A name that is not a text goes.
    package init?(stored value: JSONValue, dropped: inout DroppedFields) {
        guard let object = StoredObject(value, place: "prs.ci.question"),
            let text = object["text"]?.string, text.utf16.count <= Question.maxText,
            let head = object["head"]?.commitID, let at = object["at"]?.time
        else { return nil }
        let answer = object["answer"]
        if let answer, answer.string.map({ $0.utf16.count <= Question.maxAnswer }) != true {
            return nil
        }
        self.init(
            text: text, head: head, jobs: object.list("jobs", &dropped, \.string), at: at,
            byClaude: object.flag("byClaude", &dropped), answer: answer?.string,
            fix: object.read("fix", &dropped, \.commitID),
            step: object["step"]?.string.flatMap(NextStep.init(rawValue:)),
            answered: Self.answered(object["answered"]))
    }

    private static func answered(_ value: JSONValue?) -> Answered? {
        guard let fields = value?.object, let text = fields["text"]?.string,
            let answer = fields["answer"]?.string, text.utf16.count <= Question.maxText,
            answer.utf16.count <= Question.maxAnswer
        else { return nil }
        return Answered(text: text, byClaude: fields["byClaude"] == true, answer: answer)
    }

    package var stored: JSONValue {
        var fields: [String: JSONValue] = [
            "text": .string(text), "head": .string(head.hex), "at": .time(at),
        ]
        if !jobs.isEmpty { fields["jobs"] = .array(jobs.map(JSONValue.string)) }
        if byClaude { fields["byClaude"] = true }
        if let answer { fields["answer"] = .string(answer) }
        if let fix { fields["fix"] = .string(fix.hex) }
        if let step { fields["step"] = .string(step.rawValue) }
        if let answered {
            var kept: [String: JSONValue] = [
                "text": .string(answered.text), "answer": .string(answered.answer),
            ]
            if answered.byClaude { kept["byClaude"] = true }
            fields["answered"] = .object(kept)
        }
        return .object(fields)
    }
}

// The record of the CI rounds of a PR. The budget belongs to a chain: the head that the user
// pushed, then each commit that Bifrost pushed on top of it (a CI fix or a conflict merge). A new
// push of the user starts a new chain. File: ci, with chain, fixes, retries, handledHead,
// handled, retrying, question, userHandles and asked.
package struct CIMark: StoredValue, Sendable, Equatable {
    // The commits of the chain, oldest first. The newest CIRule.maxChain stay.
    package var chain: [CommitID] {
        didSet {
            if chain.count > CIRule.maxChain { chain = Array(chain.suffix(CIRule.maxChain)) }
        }
    }
    // The fix rounds and the re-runs of the chain.
    package var fixes: Int
    package var retries: Int
    // The head and the failed job IDs of the last failure that a CI round took. The same failure
    // never starts a second round.
    package var handledHead: CommitID?
    package var handled: [JobID]
    // The head whose failed jobs Bifrost re-ran.
    package var retrying: CommitID?
    // The question of the CI rounds, for its card.
    package var question: CIQuestion?
    // The head whose CI the user fixes: no CI round starts on it.
    package var userHandles: CommitID?
    // The head that you pressed Fix with Huginn on. Its rounds go on with the setting off, and they
    // never push or re-run anything by themselves (CIRound).
    package var asked: CommitID?

    // Fix with Huginn on this head. The failure is free again for the round, and one that you'd
    // taken over is the agent's after all.
    package mutating func ask(on head: CommitID) {
        asked = head
        if userHandles == head { userHandles = nil }
        if question?.answer == nil { question = nil }
        clearKey(of: head)
    }

    // A commit that Bifrost made for the chain, which is or may have been on the branch.
    package mutating func join(_ commit: CommitID?) {
        guard let commit, !chain.contains(commit) else { return }
        chain.append(commit)
    }

    // A fix for the head is on GitHub, so a question about that head that has no answer goes, as it
    // would hold back the notes for a later fix (CIRounds.reworkCI). One that keeps a finished fix
    // stays.
    package mutating func dropAsked(about head: CommitID) {
        guard let asked = question, asked.head == head, asked.answer == nil, asked.fix == nil
        else { return }
        question = nil
    }

    package init(
        chain: [CommitID], fixes: Int = 0, retries: Int = 0, handledHead: CommitID? = nil,
        handled: [JobID] = [], retrying: CommitID? = nil, question: CIQuestion? = nil,
        userHandles: CommitID? = nil, asked: CommitID? = nil
    ) {
        self.chain = Array(chain.suffix(CIRule.maxChain))
        self.fixes = fixes
        self.retries = retries
        self.handledHead = handledHead
        self.handled = handled
        self.retrying = retrying
        self.question = question
        self.userHandles = userHandles
        self.asked = asked
    }

    // A missing count is 0. When the read loses any field (a count, a commit, a job ID, the
    // question or a part of it), or the value is not an object, both counts read as their limits,
    // so no more fix or re-run starts on the chain. A chain with a bad commit reads as no chain.
    // A good save never writes the other fields with no chain, so a mark with no chain and with
    // any other field is damaged too: it loses its chain. Thus a mark with no chain and with spent
    // counts is a damaged mark. The names of the lost fields go in the dropped names, so the open
    // of the store logs them.
    package init?(stored value: JSONValue, dropped: inout DroppedFields) {
        var lost = DroppedFields()
        defer { for name in lost.names { dropped.add(name) } }
        guard let object = StoredObject(value, place: "prs.ci") else {
            lost.add("prs.ci")
            self.init(chain: [], fixes: CIRule.maxFixes, retries: CIRule.maxRetries)
            return
        }
        func count(_ key: String) -> Int {
            object.read(key, &lost) { $0.wholeNumber.flatMap { $0 >= 0 ? $0 : nil } } ?? 0
        }
        var chain = object.list("chain", &lost, \.commitID)
        if lost.names.contains(object.name("chain")) { chain = [] }
        if chain.isEmpty, object.fields.keys.contains(where: { $0 != "chain" && object[$0] != nil })
        {
            lost.add(object.name("chain"))
        }
        let fixes = count("fixes")
        let retries = count("retries")
        let handledHead = object.read("handledHead", &lost, \.commitID)
        let handled = object.list("handled", &lost) { $0.wholeNumber.flatMap(JobID.init) }
        let retrying = object.read("retrying", &lost, \.commitID)
        let question = object.read("question", &lost, CIQuestion.init(stored:dropped:))
        let userHandles = object.read("userHandles", &lost, \.commitID)
        let asked = object.read("asked", &lost, \.commitID)
        let spent = !lost.names.isEmpty
        self.init(
            chain: chain, fixes: spent ? max(fixes, CIRule.maxFixes) : fixes,
            retries: spent ? max(retries, CIRule.maxRetries) : retries, handledHead: handledHead,
            handled: handled, retrying: retrying, question: question, userHandles: userHandles,
            asked: asked)
    }

    package var stored: JSONValue {
        var fields: [String: JSONValue] = [:]
        if !chain.isEmpty { fields["chain"] = .array(chain.map { .string($0.hex) }) }
        if fixes > 0 { fields["fixes"] = .int(fixes) }
        if retries > 0 { fields["retries"] = .int(retries) }
        if let handledHead { fields["handledHead"] = .string(handledHead.hex) }
        if !handled.isEmpty { fields["handled"] = .array(handled.map { .int($0.value) }) }
        if let retrying { fields["retrying"] = .string(retrying.hex) }
        if let question { fields["question"] = question.stored }
        if let userHandles { fields["userHandles"] = .string(userHandles.hex) }
        if let asked { fields["asked"] = .string(asked.hex) }
        return .object(fields)
    }
}
