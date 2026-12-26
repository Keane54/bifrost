// The Reviews state of one PR, with the field names of the Electron file (docs/behaviour/
// reviews.md, "The state"). The pause end and the hidden mark of a PR are in the maps pauses and
// hidden of ReviewsState, as in the file.
import BifrostFoundation
import BifrostSessions
import Foundation

// A PR session: the Claude Code session of a round.
package struct SessionRef: Sendable, Equatable, StoredValue {
    package var sessionID: SessionID
    package var name: String
    package var shortID: ShortID?
    // The profile of the start flags of the session (PRSessionArgs.profile). A session of an
    // older file has none. File: profile.
    package var profile: String?
    // The rounds that the session ran. File: rounds, missing = 0.
    package var rounds: Int

    package init(
        sessionID: SessionID, name: String, shortID: ShortID? = nil, profile: String? = nil,
        rounds: Int = 0
    ) {
        self.sessionID = sessionID
        self.name = name
        self.shortID = shortID
        self.profile = profile
        self.rounds = rounds
    }

    package init?(stored value: JSONValue, dropped: inout DroppedFields) {
        guard let object = StoredObject(value, place: "prs.session"),
            let sessionID = object["sessionId"]?.string.flatMap({ SessionID($0) }),
            let name = object["name"]?.string
        else { return nil }
        let rounds = object.read("rounds", &dropped) { value in
            value.wholeNumber.flatMap { $0 >= 0 ? $0 : nil }
        }
        self.init(
            sessionID: sessionID, name: name,
            shortID: object.read("shortId", &dropped) { $0.string.flatMap { ShortID($0) } },
            profile: object.read("profile", &dropped, \.string), rounds: rounds ?? 0)
    }

    package var stored: JSONValue {
        var fields: [String: JSONValue] = [
            "sessionId": .string(sessionID.text), "name": .string(name),
        ]
        if let shortID { fields["shortId"] = .string(shortID.text) }
        if let profile { fields["profile"] = .string(profile) }
        if rounds > 0 { fields["rounds"] = .int(rounds) }
        return .object(fields)
    }
}

// The step of a round: it gets ready, its session runs, or Bifrost posts its result.
package enum RoundPhase: String, Sendable, Equatable {
    case preparing, running, posting
}

// The base of a PR at the moment of a review: the name of its branch, and every merge base with the
// reviewed commit. They're kept as they were, as working them out later can give another answer.
package struct ReviewedBase: Sendable, Equatable {
    package var branch: String
    // Branches that merged each other have more than one. The first is where the diff starts.
    package var mergeBases: [CommitID]

    package init(branch: String, mergeBases: [CommitID]) {
        self.branch = branch
        self.mergeBases = mergeBases
    }

    init?(_ value: JSONValue) {
        guard let fields = value.object, let branch = fields["branch"]?.string,
            let mergeBases = fields["mergeBases"]?.every(\.commitID)
        else { return nil }
        self.init(branch: branch, mergeBases: mergeBases)
    }

    var json: JSONValue {
        .object([
            "branch": .string(branch), "mergeBases": .array(mergeBases.map { .string($0.hex) }),
        ])
    }
}

// The round of a PR that runs now.
package struct ActiveRound: Sendable, Equatable, StoredValue {
    package var phase: RoundPhase
    package var startedAt: Date
    // The time of the queue entry that started the round. File: at.
    package var at: Date
    package var headSHA: CommitID?
    // The base commit of the diff of the round, so a restart can make the diff again.
    package var baseSHA: CommitID?
    package var shortID: ShortID?
    package var sessionID: SessionID?
    package var stoppedByUser: Bool
    // A round with no kind in the file is a review round.
    package var kind: PRSessionKind
    // Request rounds: each item of the round with the newest GitHub time of its comments when
    // the round read them.
    package var items: [NodeID: Date]
    // The commit that the round made: the fix of a request or a CI round, or the merge of a
    // conflict round.
    package var fixSHA: CommitID?
    // Review rounds: the token that the result of the session must give back. The Electron app
    // kept no token.
    package var token: String?
    // Conflict rounds: the commit with the conflict markers that the worktree of the round starts
    // from (the merge start in the clone of Bifrost). File: startSha.
    package var startSHA: CommitID?
    // Conflict rounds: the name of the branch that baseSHA is the tip of. nil from 1.7 and older.
    package var target: String?
    // Conflict rounds: the name of the PR's own branch, for the message of the merge. nil from an
    // older Bifrost.
    package var branch: String?
    // Review rounds: the base at the start of the round, for its result.
    package var base: ReviewedBase?
    // When the agent of a review asked you something, or nil while it doesn't wait for you. That
    // time isn't part of the round's, so startedAt moves along once you've answered.
    package var askedAt: Date?
    // The run that an update of its findings goes into (ReviewRounds.updateFindings). nil for a
    // round of its own.
    package var updates: String?

    package init(
        phase: RoundPhase, startedAt: Date, at: Date, headSHA: CommitID? = nil,
        baseSHA: CommitID? = nil, shortID: ShortID? = nil, sessionID: SessionID? = nil,
        stoppedByUser: Bool = false, kind: PRSessionKind, items: [NodeID: Date] = [:],
        fixSHA: CommitID? = nil, token: String? = nil, startSHA: CommitID? = nil,
        target: String? = nil, base: ReviewedBase? = nil, updates: String? = nil
    ) {
        self.phase = phase
        self.startedAt = startedAt
        self.at = at
        self.headSHA = headSHA
        self.baseSHA = baseSHA
        self.shortID = shortID
        self.sessionID = sessionID
        self.stoppedByUser = stoppedByUser
        self.kind = kind
        self.items = items
        self.fixSHA = fixSHA
        self.token = token
        self.startSHA = startSHA
        self.target = target
        self.base = base
        self.updates = updates
    }

    // An unknown kind gives no round, so one job never acts on a round of another job.
    package init?(stored value: JSONValue, dropped: inout DroppedFields) {
        guard let object = StoredObject(value, place: "prs.round"),
            let phase = object["phase"]?.string.flatMap(RoundPhase.init(rawValue:)),
            let startedAt = object["startedAt"]?.time, let at = object["at"]?.time
        else { return nil }
        var kind = PRSessionKind.review
        if let value = object["kind"] {
            guard let known = value.string.flatMap(PRSessionKind.init(rawValue:)) else {
                return nil
            }
            kind = known
        }
        self.init(
            phase: phase, startedAt: startedAt, at: at,
            headSHA: object.read("headSha", &dropped, \.commitID),
            baseSHA: object.read("baseSha", &dropped, \.commitID),
            shortID: object.read("shortId", &dropped) { $0.string.flatMap { ShortID($0) } },
            sessionID: object.read("sessionId", &dropped) { $0.string.flatMap { SessionID($0) } },
            stoppedByUser: object.flag("stoppedByUser", &dropped), kind: kind,
            items: object.map("items", &dropped, key: NodeID.init, \.time),
            fixSHA: object.read("fixSha", &dropped, \.commitID),
            token: object.read("token", &dropped, \.string),
            startSHA: object.read("startSha", &dropped, \.commitID),
            target: object.read("target", &dropped, \.string),
            base: object.read("base", &dropped) { ReviewedBase($0) },
            updates: object.read("updates", &dropped, \.string))
        askedAt = object.read("askedAt", &dropped, \.time)
        branch = object.read("branch", &dropped, \.string)
    }

    package var stored: JSONValue {
        var fields: [String: JSONValue] = [
            "phase": .string(phase.rawValue), "startedAt": .time(startedAt), "at": .time(at),
            "headSha": .text(headSHA?.hex), "shortId": .text(shortID?.text),
            "sessionId": .text(sessionID?.text), "stoppedByUser": .bool(stoppedByUser),
            "kind": .string(kind.rawValue),
        ]
        if let baseSHA { fields["baseSha"] = .string(baseSHA.hex) }
        if !items.isEmpty { fields["items"] = .times(items) }
        if let fixSHA { fields["fixSha"] = .string(fixSHA.hex) }
        if let token { fields["token"] = .string(token) }
        if let startSHA { fields["startSha"] = .string(startSHA.hex) }
        if let target { fields["target"] = .string(target) }
        if let branch { fields["branch"] = .string(branch) }
        if let base { fields["base"] = base.json }
        if let askedAt { fields["askedAt"] = .time(askedAt) }
        if let updates { fields["updates"] = .string(updates) }
        return .object(fields)
    }
}

// The recommendation of a review round.
package enum Recommendation: String, Sendable, Equatable, Codable {
    case approve, comment
    case requestChanges = "request-changes"
}

// The recommendation of the last review round, for the row. The result itself is in the saved
// review of the PR (ReviewRun).
package struct RecommendationMark: Sendable, Equatable, StoredValue {
    package var value: Recommendation
    package var why: String
    package var headSHA: CommitID
    // The branch the PR was for at the review, or nil from an older Bifrost.
    package var target: String?
    // The pending review on GitHub that a round of an older Bifrost made or added to. A round of
    // this one leaves nil. It doesn't prove who made that review.
    package var reviewID: NodeID?
    package var at: Date
    // True when the user deleted the draft with Approve and not with the Review panel. The row
    // then offers the Approve button. Only a mark with no draft can have a deleted draft.
    package var deleted: Bool
    // Claude's note for the user, for the Review panel. Bifrost never posts it. A mark of an
    // earlier build, or of a version 1 result, has none.
    package var note: String
    // Each finding of the round, of all kinds, for the Review panel.
    package var findings: [Finding]
    // An Approve has a text for the author, which you see before it goes. File: summary, only when
    // true.
    package var approvesWithText: Bool

    package init(
        value: Recommendation, why: String, headSHA: CommitID, reviewID: NodeID?, at: Date,
        deleted: Bool = false, note: String = "", findings: [Finding] = [], target: String? = nil,
        approvesWithText: Bool = false
    ) {
        self.approvesWithText = approvesWithText
        self.target = target
        self.value = value
        self.why = why
        self.headSHA = headSHA
        self.reviewID = reviewID
        self.at = at
        self.deleted = deleted && reviewID == nil
        self.note = note
        self.findings = findings
    }

    // Bifrost up to 1.7 shows a mark with no draft as "Looks good", whatever it suggests. So a
    // Comment or Request changes that stays on this Mac has a value that an older Bifrost doesn't
    // know: it reads no mark then, and the row waits for you.
    private static let local = "local-"

    private var savedValue: String {
        let isLocal = value != .approve && reviewID == nil && !deleted
        return (isLocal ? Self.local : "") + value.rawValue
    }

    private static func value(_ saved: String) -> Recommendation? {
        Recommendation(
            rawValue: saved.hasPrefix(local) ? String(saved.dropFirst(local.count)) : saved)
    }

    // A findings value that is not a list, null included, or one finding that does not read
    // gives no mark. A damaged list then never makes a mark look like a mark with only nits or
    // with no findings. A note that is not text is dropped alone.
    package init?(stored value: JSONValue, dropped: inout DroppedFields) {
        guard let object = StoredObject(value, place: "prs.recommendation"),
            let mark = object["value"]?.string.flatMap(Self.value),
            let why = object["why"]?.string, let headSHA = object["headSha"]?.commitID,
            let at = object["at"]?.time
        else { return nil }
        var findings: [Finding] = []
        if let list = object.fields["findings"] {
            guard let items = list.array else { return nil }
            for item in items {
                guard let finding = Finding(stored: item, dropped: &dropped) else { return nil }
                findings.append(finding)
            }
        }
        self.init(
            value: mark, why: why, headSHA: headSHA,
            reviewID: object.read("reviewId", &dropped, \.nodeID), at: at,
            deleted: object.flag("deleted", &dropped),
            note: object.read("note", &dropped, \.string) ?? "", findings: findings,
            target: object.read("target", &dropped, \.string),
            approvesWithText: object.flag("summary", &dropped))
    }

    package var stored: JSONValue {
        var fields: [String: JSONValue] = [
            "value": .string(savedValue), "why": .string(why), "headSha": .string(headSHA.hex),
            "reviewId": .text(reviewID?.text), "at": .time(at),
        ]
        if deleted { fields["deleted"] = true }
        if let target { fields["target"] = .string(target) }
        if !note.isEmpty { fields["note"] = .string(note) }
        if !findings.isEmpty { fields["findings"] = .array(findings.map(\.stored)) }
        if approvesWithText { fields["summary"] = true }
        return .object(fields)
    }
}

// The Reviews state of one PR: its sessions, its round, its handled, held and open items and
// the writes of its last request round.
package struct PRState: Sendable, Equatable, StoredValue {
    // The most held items of one PR. The newest stay.
    package static let maxHeld = 200

    // GitHub's own ID of the PR, which stays the same when its repository gets another name. File:
    // id, from the first poll that lists the PR.
    package var id: NodeID?
    // The items that Bifrost handled, by item ID.
    package var handled: [NodeID: Handled] = [:]
    // The first Copilot review: only its threads are work.
    package var firstCopilotReview: NodeID?
    package var lastReviewedCommit: CommitID?
    // The sessions of the PR. File: request and review.
    package var requestSession: SessionRef?
    package var reviewSession: SessionRef?
    // A Address comments click that waits for its round: the items from before fixFrom are work.
    package var handleOlder = false
    // A Address Copilot comments click that waits for its round.
    package var handleCopilot = false
    // A Revise or Redo click that waits for its round, so the round still takes only
    // the answered items after a restart (RoundTrigger.rework). File: reworkOnly, only when true.
    package var reworkOnly = false
    // The reviewers that Bifrost asked for a new review, by login, each with the head commit of
    // the request. File: rerequested.
    package var askedReviewers: [String: CommitID] = [:]
    // The reason of the last failed or stopped round. The row shows it with what can help (next).
    package var lastError: String? {
        didSet { step = nil }
    }
    // What can help after the failure of lastError, which goes with it. nil for a reason with no
    // step of its own. File: lastErrorStep, only when there's one. An older Bifrost skips it and
    // offers Try again.
    private var step: NextStep?
    package var next: NextStep {
        lastError == ProposalTexts.noWorkflowScope ? .afterChange : step ?? .again
    }

    // A round or the writes of one failed: the row gets the reason and what can help.
    package mutating func fail(_ failure: RoundFailure, _ kind: PRSessionKind) {
        lastError = failure.message(for: kind)
        step = failure.next(for: kind)
    }

    // The reason of the row says something else as well, and what can help stays the same. False
    // for a row with no reason.
    mutating func addToReason(_ text: String) -> Bool {
        if let error = lastError {
            let kept = step
            lastError = "\(error) \(text)"
            step = kept
        } else if let reason = waiting?.reason {
            waiting?.reason = "\(reason) \(text)"
        } else {
            return false
        }
        return true
    }

    // Why the work on the PR waits for the user (docs/behaviour/reviews.md, "Your own
    // requests"): an own request that Bifrost did not commit or push, or changes in the worktree
    // that no round made. The row shows Requires attention with the reason. Files: waitsForYou and
    // waitsForYouFiles.
    package var waiting: WaitsForYou?

    // The reason of waiting.
    package var waitsForYou: String? { waiting?.reason }

    // A round stopped for the work of a person. A reason that is there already (an own request
    // that did not go) says more, so it stays. The files of the round are newer, so they
    // replace the files that are there. adoptsKind: a kind of the new value replaces the kind
    // other of the old value.
    package mutating func keepWaiting(_ new: WaitsForYou, adoptsKind: Bool) {
        var kept = waiting ?? new
        if !new.files.isEmpty {
            kept.files = new.files
            kept.fileCount = new.fileCount
        }
        if adoptsKind, kept.kind == .other { kept.kind = new.kind }
        waiting = kept
    }
    package var round: ActiveRound?
    package var recommendation: RecommendationMark?
    // The time of the last Review click or of the last posts of a round.
    package var actedAt: Date?
    // The writes of the last request round that are not all sent.
    package var outbox: Outbox?
    // The open questions of Claude, by item ID.
    package var questions: [NodeID: Question] = [:]
    // The items of a failed or a stopped request round, oldest first, each one time. They wait
    // for Try again, Address comments or a newer trusted comment.
    package var held: [NodeID] = []
    // The sentFrom mark (Question.sentFrom) of each item whose question went while a reply of an
    // earlier Apply may still be on GitHub: a held item whose new held change the round couldn't
    // keep, a sharer a rework dropped, or an item the user handled. The item's next question takes
    // it back, so its Apply still looks before it posts. A held item keeps it while it's held, any
    // other for a day (pruneSentFrom). File: keptSentFrom, only when there's one.
    package var keptSentFrom: [NodeID: KeptSentFrom] = [:]
    // The GitHub update time of the PR at the last full read of a request round.
    package var checkedAt: Date?
    // The conflict attempt on the last pair of a head and a base. File: conflict.
    package var conflict: ConflictMark?
    // The budget, the handled failure and the question of the CI rounds. File: ci.
    package var ci: CIMark?
    // What the user should know about the checks of the last round's turn. File: checksNote, only
    // when there's one.
    package var checksNote: ChecksNote?
    // A Resolve conflicts click that waits for its conflict round, until the round ends. File:
    // resolveNow.
    package var resolveNow = false
    // True when the read of the record of the PR in the file dropped a field, or the record was
    // not an object. The record can then lack the conflict mark of a pair that Bifrost tried, so
    // the first poll that lists the PR counts its pair as tried (ReviewRounds.queueConflicts).
    // An explicit null in conflict or ci counts as a lost mark too. The file keeps the doubt
    // (markInDoubt, only when true) until a poll settles it, so a quit does not lose it.
    package var markInDoubt = false
    // The time of the first complete poll that left out this own PR, whatever GitHub said about it
    // (ReviewRounds.dropIfClosed). A poll that lists the PR again, or the end of its copy, clears
    // it. Files: leftOutSince and leftOutNoted.
    package var leftOutSince: Date?
    // True after the Event log line about the kept copy of a PR that was left out for a day: the
    // line shows one time for each time that the search leaves the PR out.
    package var leftOutNoted = false
    // The leftOutSince of a PR whose copy went while its cards stayed: the start of their
    // WorkRule.keptLimit. A poll that lists the PR again clears it. File: keptSince, only when
    // there's one. An older Bifrost skips it, and drops the cards of a closed PR at its next poll.
    package var keptSince: Date?

    package init() {}

    // A value that is not an object gives the empty state, as the Electron app does.
    package init(stored value: JSONValue, dropped: inout DroppedFields) {
        self.init()
        var lost = DroppedFields()
        var savedDoubt = false
        defer {
            for name in lost.names { dropped.add(name) }
            markInDoubt = !lost.names.isEmpty || savedDoubt
        }
        guard let object = StoredObject(value, place: "prs") else {
            lost.add("prs")
            return
        }
        id = object.read("id", &lost, \.nodeID)
        handled = object.map("handled", &lost, key: NodeID.init, Handled.init(stored:dropped:))
        firstCopilotReview = object.read("firstCopilotReview", &lost, \.nodeID)
        lastReviewedCommit = object.read("lastReviewedCommit", &lost, \.commitID)
        requestSession = object.read("request", &lost, SessionRef.init(stored:dropped:))
        reviewSession = object.read("review", &lost, SessionRef.init(stored:dropped:))
        handleOlder = object.flag("handleOlder", &lost)
        handleCopilot = object.flag("handleCopilot", &lost)
        reworkOnly = object.flag("reworkOnly", &lost)
        askedReviewers = object.map(
            "rerequested", &lost, key: { $0.isEmpty ? nil : $0 }, \.commitID)
        lastError = object.read("lastError", &lost, \.string)
        step = object["lastErrorStep"]?.string.flatMap(NextStep.init(rawValue:))
        if let reason = object.read("waitsForYou", &lost, \.string) {
            let files = object.list("waitsForYouFiles", &lost, \.string)
            let kind = object.read("waitsForYouKind", &lost, \.string)
                .flatMap(WaitsForYou.Kind.init(rawValue:))
            let count = object.read("waitsForYouFileCount", &lost) { $0.wholeNumber }
            waiting = WaitsForYou(
                reason: reason, files: files, fileCount: count, kind: kind ?? .other)
        }
        round = object.read("round", &lost, ActiveRound.init(stored:dropped:))
        recommendation = object.read(
            "recommendation", &lost, RecommendationMark.init(stored:dropped:))
        actedAt = object.read("actedAt", &lost, \.time)
        outbox = object.read("outbox", &lost, Outbox.init(stored:dropped:))
        questions = object.map(
            "questions", &lost, key: NodeID.init, Question.init(stored:dropped:))
        held = Self.newest(unique(object.list("held", &lost, \.nodeID)))
        keptSentFrom = object.map(
            "keptSentFrom", &lost, key: NodeID.init, KeptSentFrom.init(stored:dropped:))
        checkedAt = object.read("checkedAt", &lost, \.time)
        conflict = object.read("conflict", &lost, ConflictMark.init(stored:dropped:))
        ci = object.read("ci", &lost, CIMark.init(stored:dropped:))
        checksNote = object.read("checksNote", &lost, ChecksNote.init(stored:dropped:))
        resolveNow = object.flag("resolveNow", &lost)
        // Bifrost never writes null here, so a null is a mark that something damaged.
        for key in ["conflict", "ci"] where object.fields[key] == .null {
            lost.add(object.name(key))
        }
        savedDoubt = object.flag("markInDoubt", &lost)
        leftOutSince = object.read("leftOutSince", &lost, \.time)
        leftOutNoted = object.flag("leftOutNoted", &lost)
        keptSince = object.read("keptSince", &lost, \.time)
    }

    package var stored: JSONValue {
        var fields: [String: JSONValue] = [
            "handled": .stored(handled),
            "firstCopilotReview": .text(firstCopilotReview?.text),
            "lastReviewedCommit": .text(lastReviewedCommit?.hex),
            "request": requestSession?.stored ?? .null,
            "review": reviewSession?.stored ?? .null,
            "handleOlder": .bool(handleOlder),
            "handleCopilot": .bool(handleCopilot),
            "rerequested": .object(askedReviewers.mapValues { .string($0.hex) }),
            "lastError": .text(lastError),
            "round": round?.stored ?? .null,
            "recommendation": recommendation?.stored ?? .null,
            "actedAt": .time(actedAt),
            "outbox": outbox?.stored ?? .null,
            "questions": .stored(questions),
            "held": .array(held.map { .string($0.text) }),
            "checkedAt": .time(checkedAt),
        ]
        if let waiting {
            fields["waitsForYou"] = .string(waiting.reason)
            if !waiting.files.isEmpty {
                fields["waitsForYouFiles"] = .array(waiting.files.map(JSONValue.string))
                if waiting.fileCount > waiting.files.count {
                    fields["waitsForYouFileCount"] = .int(waiting.fileCount)
                }
            }
            if waiting.kind != .other { fields["waitsForYouKind"] = .string(waiting.kind.rawValue) }
        }
        if let id { fields["id"] = .string(id.text) }
        if lastError != nil, let step { fields["lastErrorStep"] = .string(step.rawValue) }
        if let conflict { fields["conflict"] = conflict.stored }
        if let ci { fields["ci"] = ci.stored }
        if let checksNote { fields["checksNote"] = checksNote.stored }
        if markInDoubt { fields["markInDoubt"] = .bool(true) }
        if resolveNow { fields["resolveNow"] = true }
        if reworkOnly { fields["reworkOnly"] = true }
        if !keptSentFrom.isEmpty { fields["keptSentFrom"] = .stored(keptSentFrom) }
        if let leftOutSince {
            fields["leftOutSince"] = .time(leftOutSince)
            if leftOutNoted { fields["leftOutNoted"] = .bool(true) }
        }
        if let keptSince { fields["keptSince"] = .time(keptSince) }
        return .object(fields)
    }

    // Take what a good read says about the conversations of the questions (Question.hear). One
    // that the read doesn't list keeps its mark. A question about the body of a review or a PR
    // comment has no conversation, so it never gets one.
    package mutating func hear(_ threads: [PRThread]) {
        for thread in threads { questions[thread.id]?.hear(resolved: thread.resolved) }
        dropStaleScopeReason()
    }

    // The items that wait on what GitHub says about their conversations: the questions that aren't
    // resolved as far as Bifrost knows, and what a failed round held while its reason shows.
    // Nothing waits for a quiet question or one the user brought back, and a comment outside a
    // conversation is never resolved.
    package var unresolvedItems: Set<NodeID> {
        let open = questions.filter {
            $0.value.kind != .comment && ($0.value.thread == nil || $0.value.thread == .reopened)
        }.keys
        return Set(open).union(lastError == nil ? [] : held).subtracting([CIHold.item])
    }

    // A round spends the rework click (reworkOnly) only when it took every item the user has
    // answered. A rework the user asked for while another round ran or posted keeps the click, so
    // its own round still takes only the answered items after a restart.
    package mutating func spendRework(took items: some Sequence<NodeID>) {
        let took = Set(items)
        if questions.allSatisfy({ $0.value.answer == nil || took.contains($0.key) }) {
            reworkOnly = false
        }
    }

    // Clear each click on the PR of the user that waits for its round.
    package mutating func clearClicks() {
        handleOlder = false
        handleCopilot = false
        reworkOnly = false
        resolveNow = false
    }

    // What outlives the copy of a PR that the poll no longer lists: the cards, the held items, and
    // the conflict and CI marks, so a PR that comes back starts no round for work Bifrost already
    // did.
    package var hasCards: Bool {
        !questions.isEmpty || !held.isEmpty || conflict != nil || ci != nil
    }

    // Clear what hasCards names, with the writes of a round or an Apply that never went. An own
    // request's outbox stays, as it goes with the user's change in the copy. The held refs are the
    // caller's.
    package mutating func clearCards() {
        questions = [:]
        held = []
        keptSentFrom = [:]
        conflict = nil
        ci = nil
        if outbox?.own != true { outbox = nil }
        if round == nil { lastError = nil }
    }

    // Clear what goes with the copy of the PR: its session, its clicks, the round of the user's PR
    // and the reason that its changes wait for.
    package mutating func clearCopy() {
        clearClicks()
        requestSession = nil
        waiting = nil
        checksNote = nil
        leftOutSince = nil
        leftOutNoted = false
        if round?.kind.isMine == true { round = nil }
    }

    // Add the items to the held items. Each item shows one time, at its newest place. The newest
    // maxHeld stay.
    package mutating func hold(_ items: some Sequence<NodeID>) {
        let added = unique(Array(items))
        let new = Set(added)
        held = Self.newest(held.filter { !new.contains($0) } + added)
    }

    // The workflow-scope reason of a refused Apply only means something while a pending card
    // holds a workflow change that Apply could still push, so it goes once none does: after
    // Dismiss, or once the card has gone out of date or quiet.
    package mutating func dropStaleScopeReason() {
        guard lastError == ProposalTexts.noWorkflowScope else { return }
        let pending = questions.values.contains { question in
            guard question.answer == nil, !question.outOfDate, !question.isQuiet,
                case .change(let held) = question.ask
            else { return false }
            return held.touchesWorkflow
        }
        if !pending { lastError = nil }
    }

    // Put the sentFrom mark of the item's question aside as the question goes, when it has one.
    package mutating func keepSentFrom(_ item: NodeID, now: Date) {
        guard let from = questions[item]?.sentFrom else { return }
        keptSentFrom[item] = KeptSentFrom(from: from, at: now)
    }

    // A kept mark of an item that isn't held goes a day after it was put aside, so a thread that
    // never comes back doesn't keep it for good.
    package mutating func pruneSentFrom(now: Date) {
        let held = Set(self.held)
        keptSentFrom = keptSentFrom.filter {
            held.contains($0.key) || now.timeIntervalSince($0.value.at) < KeptSentFrom.limit
        }
    }

    // Drop the outbox: each item whose writes all went is handled, with the time that the round
    // read as its reply time, and with hold the other items of the outbox are held. An applying
    // outbox passes hold false, so its items keep their proposals for the next Apply, all but the
    // ones that went (dropApplied). The result is the items that it handled.
    @discardableResult
    package mutating func dropOutbox(now: Date, hold: Bool) -> Set<NodeID> {
        guard let outbox else { return [] }
        var states: [NodeID: [PostState]] = [:]
        var order: [NodeID] = []
        for post in outbox.posts {
            guard let item = post.item else { continue }
            if states[item] == nil { order.append(item) }
            states[item, default: []].append(post.state)
        }
        let done = order.filter { states[$0]?.allSatisfy { $0 == .done } == true }
        for item in done {
            handled[item] = Handled(at: now, lastReplyAt: outbox.seen[item] ?? now)
        }
        let finished = Set(done)
        held.removeAll { finished.contains($0) }
        if hold { self.hold(order.filter { !finished.contains($0) }) }
        dropApplied(outbox)
        self.outbox = nil
        return finished
    }

    // The proposals that an applying outbox sent (OutboxRules.applied) leave the questions, so no
    // later Apply posts them a second time. One whose answer may have gone keeps its card with the
    // outbox's start (Question.sentFrom), so its next Apply looks on GitHub before it posts. A
    // held CI fix that went adds the commit the branch now has to the CI chain it was made in, so
    // it keeps counting in that chain's budget, as a fix a round pushes does, and takes the
    // question about the head it was made for. Any other outbox changes nothing.
    package mutating func dropApplied(_ outbox: Outbox) {
        guard outbox.applying else { return }
        let applied = OutboxRules.applied(outbox)
        if applied.contains(CIHold.item), let pushed = OutboxRules.pushedHead(outbox),
            var mark = ci
        {
            if mark.chain.contains(outbox.headSHA), !mark.chain.contains(pushed) {
                mark.chain.append(pushed)
            }
            mark.dropAsked(about: outbox.headSHA)
            ci = mark
        }
        for item in applied { questions[item] = nil }
        for item in OutboxRules.maybeSent(outbox) {
            guard let question = questions[item] else { continue }
            questions[item]?.sentFrom = min(question.sentFrom ?? outbox.startedAt, outbox.startedAt)
        }
    }

    // The change that a fix of your draft stands for, while a card of it could still be applied:
    // nobody sent it back, and it isn't out of date. It can answer several comments, so the quiet
    // cards only count once there's no other.
    package func heldChange(of owner: NodeID) -> HeldChange? {
        var found: HeldChange?
        for question in questions.values where !question.isQuiet {
            guard case .change(let held) = question.ask, held.owner == owner else { continue }
            if question.outOfDate { return nil }
            found = held
        }
        guard let found, !ProposalRules.sentBack(found.commit, in: self) else { return nil }
        return found
    }

    // The items whose cards hold one of these fixes, by its owner.
    package func items(holding fixes: Set<NodeID>) -> Set<NodeID> {
        Set(
            questions.filter { _, question in
                guard case .change(let held) = question.ask else { return false }
                return fixes.contains(held.owner)
            }.keys)
    }

    // A submission of yours pushed these held commits, and GitHub has them as made. Their cards go
    // as they do after an Apply, so no round takes those comments again.
    package mutating func landed(_ commits: Set<CommitID>, as made: CommitID, at time: Date) {
        for (item, question) in questions {
            guard case .change(let change) = question.ask, commits.contains(change.commit) else {
                continue
            }
            if item == CIHold.item {
                CIHold.land(made, in: &self)
            } else {
                handled[item] = Handled(at: time, lastReplyAt: question.seenUntil)
                questions[item] = nil
                held.removeAll { $0 == item }
            }
        }
        dropStaleScopeReason()
    }

    // The held commits the PR still needs: each one a question holds, the one an applying outbox
    // has yet to push, the merge a conflict mark keeps and the fix a CI question keeps. Every other
    // held ref of the PR can go (HeldChanges.prune).
    package var heldCommits: Set<CommitID> {
        var commits: Set<CommitID> = []
        for question in questions.values {
            if case .change(let change) = question.ask { commits.insert(change.commit) }
        }
        for post in outbox?.posts ?? [] where outbox?.applying == true {
            if case .commit(_, _, let commit?) = post.write { commits.insert(commit) }
        }
        if let merge = conflict?.kept { commits.insert(merge.commit) }
        if let fix = ci?.question?.fix { commits.insert(fix) }
        return commits
    }

    private static func newest(_ items: [NodeID]) -> [NodeID] {
        Array(items.suffix(maxHeld))
    }
}

// Why the work on a PR waits for the user, and the files of the worktree that are not on GitHub,
// as Bifrost found them at that time: the changes that the safety net stopped a round for, or the
// change of an own request that did not go. With files, the row offers Discard changes.
package struct WaitsForYou: Sendable, Equatable {
    // The cause decides the short text of the row. other keeps Requires attention with the reason
    // as tip.
    package enum Kind: String, Sendable {
        // The safety net stopped a conflict round for changes that are not on GitHub.
        case unpushed
        // The user asked for a change while Claude resolved conflicts.
        case askAgain
        // The safety net stopped a request round for changes that are not on GitHub.
        case unpushedRequest
        // The safety net stopped a CI round for changes that are not on GitHub. An older build
        // reads it as other.
        case unpushedCI
        case other
    }

    // The state keeps at most this count of names. Discard changes and the drop read the
    // worktree again for the real list.
    package static let maxNames = 5

    package var reason: String
    // The first names of the files, sorted as the caller gave them. A bigger list shortens here,
    // and fileCount holds the full count.
    package private(set) var names: [String]
    package var fileCount: Int
    package var kind: Kind

    // The files in the state: the first names (maxNames). Setting the files sets the count too.
    package var files: [String] {
        get { names }
        set {
            names = Array(newValue.prefix(Self.maxNames))
            fileCount = newValue.count
        }
    }

    package init(reason: String, files: [String] = [], fileCount: Int? = nil, kind: Kind = .other) {
        self.reason = reason
        names = Array(files.prefix(Self.maxNames))
        self.fileCount = max(fileCount ?? files.count, names.count)
        self.kind = kind
    }
}

// The sentFrom mark of an item with no question now (PRState.keptSentFrom): the start of the
// Apply whose reply may be on GitHub, and when the mark was put aside. File: {from, at}.
package struct KeptSentFrom: Sendable, Equatable, StoredValue {
    // How long the mark of an item that isn't held waits for the item's next question.
    package static let limit: TimeInterval = 24 * 60 * 60

    package var from: Date
    package var at: Date

    package init(from: Date, at: Date) {
        self.from = from
        self.at = at
    }

    package init?(stored value: JSONValue, dropped: inout DroppedFields) {
        guard let object = StoredObject(value, place: "prs.keptSentFrom"),
            let from = object["from"]?.time, let at = object["at"]?.time
        else { return nil }
        self.init(from: from, at: at)
    }

    package var stored: JSONValue { ["from": .time(from), "at": .time(at)] }
}

// The items in their order, each one time at its first place.
private func unique(_ items: [NodeID]) -> [NodeID] {
    var seen: Set<NodeID> = []
    return items.filter { seen.insert($0).inserted }
}
