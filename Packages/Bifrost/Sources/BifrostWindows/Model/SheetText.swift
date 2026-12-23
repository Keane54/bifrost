// What the sheets of the review window say about what goes to GitHub and what stays here
// (docs/behaviour/review-window.md, "Submitting"), as plain values. The rules for sending are in
// Submission and Submitter, and nothing here decides about them.
import BifrostFoundation
import BifrostReviews
import BifrostSessions
import Foundation

package enum SheetText {
    package static let staysHere = "Stays in Bifrost"
    package static let audience = "Everyone who can see the pull request sees it"
    package static let nothingPrivate = "Nothing private here"
    package static let checksAgain = "Checks may run again."
    package static let resolves = "Resolves the conversation"

    package static func goes(as account: String) -> String { "Goes to GitHub as \(account)" }

    // MARK: - Why Approve is off

    // It's beside Approve, with what you can do about it. The approval has checks of its own when
    // it goes, so this one only says early what those would say.
    package struct ApproveWait: Sendable, Equatable {
        package enum Tone: Sendable { case failed, running, waits }
        // Where you see to it.
        package enum Place: Sendable { case checks, changes, newChanges }

        package var title: String
        package var detail: String?
        package var tone: Tone
        package var place: Place
        package var button: String
    }

    // news: the pull request has gone on since the comparison on the screen. checks: the ones of
    // its head, or nil while they aren't here.
    package static func approveWait(
        news: FilesText.News?, checks: HeadChecks?, hasLooked: Bool
    ) -> ApproveWait? {
        if let news {
            return ApproveWait(
                title: news.text, detail: "View it before approving", tone: .waits,
                place: .newChanges, button: news.button)
        }
        func checksWait(_ detail: String, _ tone: ApproveWait.Tone) -> ApproveWait {
            ApproveWait(
                title: "Checks must pass before approval", detail: detail, tone: tone,
                place: .checks, button: "View checks")
        }
        guard let checks else {
            return checksWait("The checks haven\u{2019}t been loaded", .waits)
        }
        switch ApproveGuard.refusal(of: checks) {
        case nil: break
        case .ciFailing:
            let failed = checks.checks.filter {
                if case .failed = $0.outcome { true } else { false }
            }
            return checksWait(count(failed, "failed"), .failed)
        case .ciRunning:
            return checksWait(
                count(checks.checks.filter { $0.outcome == .running }, "running"), .running)
        case .noChecks: return checksWait("No checks on this commit", .waits)
        case .checksBehind: return checksWait("The checks are for another commit", .waits)
        case .mergeUnsettled:
            return checksWait("GitHub hasn\u{2019}t finished its test merge", .running)
        default: return checksWait("The result of the checks is unknown", .waits)
        }
        if hasLooked { return nil }
        return ApproveWait(
            title: "Review the changes before approving", detail: nil, tone: .waits,
            place: .changes, button: "Review changes")
    }

    // "integration-tests failed", or "3 checks failed".
    private static func count(_ checks: [HeadCheck], _ how: String) -> String {
        switch checks.count {
        case 0: "Checks \(how)"
        case 1: "\(withoutHiddenCharacters(checks[0].name)) \(how)"
        default: "\(checks.count) checks \(how)"
        }
    }

    // MARK: - What goes

    // One thing that goes to GitHub.
    package struct Going: Sendable, Equatable, Identifiable {
        package enum Kind: String, Sendable {
            case push = "Push"
            case comment = "Comment"
            case reply = "Reply"
            case resolve = "Resolve"
            case review = "Review"
            case request = "Request"
        }

        // What takes it out of the draft again.
        package enum Part: Sendable, Equatable {
            case text(UUID)
            case tick(NodeID)
            case fix(NodeID)
        }

        package var id: String
        package var kind: Kind
        // A commit, a person or a verdict.
        package var name: String?
        // Where it's put: the lines, or the branch and the commit under it.
        package var place: String?
        package var text: String?
        package var suggestion: Suggestion?
        package var note: String?
        // How it went. nil until it's been tried.
        package var state: State?
        package var part: Part?
    }

    // A suggestion in a comment, drawn as the change it makes.
    package struct Suggestion: Sendable, Equatable {
        package var path: String
        // The first of its lines.
        package var start: Int
        package var old: [String]
        package var new: [String]
    }

    // What's before the suggestion, and the change. nil when it has none, or when it isn't the one
    // thing at the end: then all of it shows as it was typed.
    private static func suggestion(_ note: DraftNote) -> (before: String, change: Suggestion)? {
        let place = note.anchor.place
        let text = note.text.trimmed()
        guard place.side == .right, let start = text.range(of: "```") else { return nil }
        let fence = text[start.lowerBound...].prefix { $0 == "`" }
        let rest = text[fence.endIndex...]
        guard rest.hasPrefix("suggestion\n"), rest.hasSuffix(fence) else { return nil }
        var new = rest.dropFirst("suggestion\n".count).dropLast(fence.count)
        guard !new.contains(fence) else { return nil }
        if new.last == "\n" { new.removeLast() }
        func lines(_ text: some StringProtocol) -> [String] { text.components(separatedBy: "\n") }
        return (
            String(text[..<start.lowerBound]).trimmed(),
            Suggestion(
                path: place.path, start: place.startLine ?? place.line,
                old: lines(note.anchor.text), new: new.isEmpty ? [] : lines(new))
        )
    }

    // "refunds.ts:52\u{2013}53"
    package static func place(_ place: FindingPlace) -> String {
        let name = withoutHiddenCharacters(FileName(place.path).name)
        let start = place.startLine.flatMap { $0 == place.line ? nil : "\($0)\u{2013}" } ?? ""
        return "\(name):\(start)\(place.line)" + (place.side == .left ? ", old" : "")
    }

    package static func place(_ full: FullThread) -> String {
        let name = withoutHiddenCharacters(FileName(full.thread.path).name)
        if full.isOutdated { return "\(name), outdated" }
        return full.thread.line.map { "\(name):\($0)" } ?? name
    }

    package enum State: String, Sendable {
        case sending = "Sending\u{2026}"
        case sent = "Sent"
        case refused = "Refused"
        case onlyYou = "Only you can see it"
        case notConfirmed = "Not confirmed"
    }

    // The draft before the click: the push first, as nothing says "fixed" before it's there, and
    // your comments before your replies. The summary has a box of its own.
    // push: the fixes as the one commit they make, once that's there.
    package static func going(
        _ draft: ReviewDraft, push: [SentFix], branch: String, head: CommitID, account: String,
        thread: (NodeID) -> FullThread?
    ) -> [Going] {
        let top = "To \(withoutHiddenCharacters(branch)), on top of \(head.short)"
        var all = push.map {
            Going(
                id: "fix:\($0.id.text)", kind: .push, name: withoutHiddenCharacters($0.name),
                place: top, note: files($0.paths), part: .fix($0.id))
        }
        all += draft.comments.filter(\.finished).map {
            let suggestion = suggestion($0)
            return Going(
                id: $0.id.uuidString, kind: .comment, place: place($0.anchor.place),
                text: suggestion?.before ?? $0.text, suggestion: suggestion?.change,
                part: .text($0.id))
        }
        let ticks = Set(draft.resolves.map(\.conversation))
        let unfinished = Set(
            draft.replies.filter { !$0.finished && !$0.text.trimmed().isEmpty }
                .map(\.conversation))
        let replies = draft.replies.filter(\.finished)
        all += replies.map { reply in
            let talk = thread(reply.conversation)
            return Going(
                id: reply.id.uuidString, kind: .reply, name: answered(talk, account),
                place: talk.flatMap(place), text: reply.text,
                note: ticks.contains(reply.conversation) && !unfinished.contains(reply.conversation)
                    ? resolves : nil, part: .text(reply.id))
        }
        let answered = Set(replies.map(\.conversation))
        // A tick beside a reply that isn't finished waits for that one.
        for id in draft.resolves.map(\.conversation)
        where !answered.contains(id) && !unfinished.contains(id) {
            let talk = thread(id)
            all.append(
                Going(
                    id: "tick:\(id.text)", kind: .resolve, name: Self.answered(talk, account),
                    place: talk.flatMap(place), part: .tick(id)))
        }
        return all
    }

    // A list that's on its way, with what became of each.
    package static func going(
        _ list: [Submission.Operation], step: SubmissionStep?, branch: String, commit: String,
        account: String, thread: (NodeID) -> FullThread?
    ) -> [Going] {
        list.flatMap { operation -> [Going] in
            let state = state(operation, step)
            func one(
                _ kind: Going.Kind, name: String? = nil, place: String? = nil,
                text: String? = nil, note: String? = nil
            ) -> Going {
                Going(
                    id: "\(operation.id)", kind: kind, name: name, place: place, text: text,
                    note: note, state: state)
            }
            switch operation.content {
            case .push(let push):
                return [
                    one(
                        .push, name: name(of: push.message),
                        place: "To \(withoutHiddenCharacters(branch)), on top of "
                            + push.from.short,
                        note: files(push.paths))
                ]
            case .reply(let reply):
                let talk = thread(reply.conversation)
                return [
                    one(
                        .reply, name: answered(talk, account),
                        place: talk.flatMap(place), text: reply.text)
                ]
            case .resolve(let tick):
                let talk = thread(tick.conversation)
                return [
                    one(
                        .resolve, name: answered(talk, account),
                        place: talk.flatMap(place))
                ]
            case .review(let review):
                let comments = review.comments.enumerated().map { index, comment in
                    Going(
                        id: "\(operation.id):\(index)", kind: .comment,
                        place: place(
                            FindingPlace(
                                path: comment.path, line: comment.line, side: comment.side,
                                startLine: comment.startLine)),
                        text: comment.body, state: state)
                }
                let whole = one(
                    .review, name: operation.title, place: "On \(commit)",
                    text: review.body.isEmpty ? nil : review.body)
                return [whole] + comments
            case .request(let reviewers):
                return [
                    one(
                        .request,
                        name: reviewers.map { withoutHiddenCharacters($0.login) }
                            .joined(separator: ", "))
                ]
            case nil: return [one(.review, name: operation.title)]
            }
        }
    }

    private static func state(
        _ operation: Submission.Operation, _ step: SubmissionStep?
    ) -> State? {
        if step == .sending(operation.id) { return .sending }
        return switch operation.state {
        case .notSent: operation.reason == nil ? nil : .refused
        case .confirmed: .sent
        case .hidden: .onlyYou
        case .sent, .unsure, .differs, .other: .notConfirmed
        }
    }

    // The last one who said something there, apart from you.
    private static func answered(_ thread: FullThread?, _ account: String) -> String? {
        let others = thread?.thread.comments.map(\.author.login).filter {
            $0.lowercased() != account.lowercased()
        }
        return others?.last.map { "To \(withoutHiddenCharacters($0))" }
    }

    private static func name(of message: String) -> String {
        withoutHiddenCharacters(FixText.name(message))
    }

    // "refunds.ts and 2 more files"
    package static func files(_ paths: [String]) -> String? {
        guard let first = paths.first.map({ withoutHiddenCharacters(FileName($0).name) }) else {
            return nil
        }
        return switch paths.count {
        case 1: first
        case 2: "\(first) and 1 more file"
        default: "\(first) and \(paths.count - 1) more files"
        }
    }

    // MARK: - What stays

    // One thing only you can see, for beside what goes.
    package struct Staying: Sendable, Equatable, Identifiable {
        package enum Kind: String, Sendable {
            case comment = "Unfinished"
            case reply = "Unfinished reply"
            case note = "Note"
            case finding = "Finding"
        }

        package var id: String
        package var kind: Kind
        package var place: String?
        package var text: String
        // The box to go on with, for what isn't finished.
        package var box: UUID?
    }

    package static func staying(
        _ draft: ReviewDraft, notes: [PrivateNote], findings: [SavedFinding],
        thread: (NodeID) -> FullThread?
    ) -> [Staying] {
        func isEmpty(_ text: String) -> Bool { text.trimmed().isEmpty }
        let comments = draft.comments.filter { !$0.finished && !isEmpty($0.text) }.map {
            Staying(
                id: $0.id.uuidString, kind: .comment, place: place($0.anchor.place),
                text: $0.text, box: $0.id)
        }
        let replies = draft.replies.filter { !$0.finished && !isEmpty($0.text) }.map { reply in
            Staying(
                id: reply.id.uuidString, kind: .reply,
                place: thread(reply.conversation).flatMap(place),
                text: reply.text, box: reply.id)
        }
        let notes = notes.filter { !isEmpty($0.text) }.map {
            Staying(
                id: $0.id.uuidString, kind: .note,
                place: $0.anchor.map { place($0.place) }, text: $0.text)
        }
        let findings = findings.map {
            Staying(
                id: "finding:\($0.id)", kind: .finding,
                place: $0.finding.place.map(place), text: $0.current.body)
        }
        return comments + replies + notes + findings
    }

    // MARK: - The foot

    // "9 files remaining · 1 unedited agent comment"
    package static func foot(left: String?, agents: Int) -> String? {
        let parts = [left, AgentReviewText.agentsWords(agents)].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " \u{00b7} ")
    }
}
