// The clicks on Ready for review, and on Edit and Delete of a comment you've sent
// (docs/behaviour/reviews.md, "Small changes of your own"). Each is a fresh read, one write, and
// GitHub's answer.
// - What's on GitHub has to be what was on the screen, or nothing goes.
// - A write in doubt is never sent again by itself. A click then only looks, and so does each good
//   poll, until GitHub has it or half a minute has passed without it.
// - Only memory knows of that. After a restart the read before the next write finds the first one.
// - What GitHub said no to or didn't answer is a record in the Event log, once for each click.
import BifrostFoundation
import BifrostSessions
import Foundation
import Observation

@MainActor
@Observable
package final class OwnChanges {
    // The pull request, or one comment in it.
    package struct Place: Hashable, Sendable {
        package var pr: PRKey
        package var comment: NodeID?

        package init(_ pr: PRKey, _ comment: NodeID? = nil) {
            self.pr = pr
            self.comment = comment
        }
    }

    private struct Sent: Equatable {
        var change: OwnChange
        var at: Date
        // Why there was no answer, and whether the Event log has it.
        var lost: GitHubError?
        var isLogged = false
    }

    // What GitHub has, seen from the change.
    private enum Sight {
        case done
        // It can still be made, on this node.
        case open(NodeID)
        case stopped(OwnChangeResult)
    }

    // The last result of each, until clear or the next click.
    package private(set) var results: [Place: OwnChangeResult] = [:]
    package private(set) var running: Set<Place> = []
    private var inDoubt: [Place: Sent] = [:]

    @ObservationIgnored private let sends: Bool
    @ObservationIgnored private let github: GitHubClient
    @ObservationIgnored private let turns: PRTurns
    @ObservationIgnored private let ended: @MainActor () -> Void
    @ObservationIgnored private let eventLine: @MainActor (String) -> Void
    @ObservationIgnored private let log: LogWriter
    @ObservationIgnored private let now: () -> Date

    // sends: false leaves every write out. ended asks for a poll, and eventLine and log write to
    // the Event log.
    package init(
        sends: Bool, github: GitHubClient, turns: PRTurns,
        ended: @escaping @MainActor () -> Void = {},
        eventLine: @escaping @MainActor (String) -> Void = { _ in }, log: LogWriter = .none,
        now: @escaping () -> Date = Date.init
    ) {
        self.sends = sends
        self.github = github
        self.turns = turns
        self.ended = ended
        self.eventLine = eventLine
        self.log = log
        self.now = now
    }

    // One was sent and may be there, so a click only looks for it.
    package func isInDoubt(_ place: Place) -> Bool { inDoubt[place] != nil }

    package func draft(_ pr: PRKey) async throws(GitHubError) -> DraftNow {
        try await OwnQueries.draft(pr, on: github)
    }

    package func comments(_ ids: [NodeID]) async throws(GitHubError) -> [NodeID: SentComment] {
        try await OwnQueries.comments(ids, on: github)
    }

    package func make(_ change: OwnChange, on pr: PRKey, click: UserClick) async {
        let place = Place(pr, change.comment)
        guard running.insert(place).inserted else { return }
        results[place] = nil
        results[place] = await result(place, change, click: click)
        running.remove(place)
    }

    // The result has been seen.
    package func clear(_ place: Place) { results[place] = nil }

    // What it said about a click that got nowhere is old news. One in doubt still says so.
    package func forget(_ place: Place) {
        if case .done? = results[place] { return }
        if !isInDoubt(place) { results[place] = nil }
    }

    // Look for each one in doubt. For after each good poll, so Refresh does it too.
    package func check() async {
        for (place, sent) in inDoubt where !running.contains(place) {
            let result = await settle(place, sent)
            // A click in the meantime has its own result.
            guard let result, inDoubt[place] == sent, !running.contains(place) else { continue }
            results[place] = end(place, result)
        }
    }

    private func result(
        _ place: Place, _ change: OwnChange, click: UserClick
    ) async -> OwnChangeResult {
        guard sends else { return .switchedOff }
        if let sent = inDoubt[place] {
            guard let result = await settle(place, sent) else { return .notConfirmed }
            return end(place, result)
        }
        if turns.isTaken(place.pr) { return .busy }
        await turns.take(place.pr)
        defer { turns.give(place.pr) }
        let node: NodeID
        do throws(GitHubError) {
            let sight = try await look(place.pr, change)
            log.worked(.reading(place.pr))
            switch sight {
            // A click from before a restart got there, or you did the same on GitHub.
            case .done:
                log.worked(change.task(place.pr))
                return .done(change)
            case .stopped(let why): return why
            case .open(let id): node = id
            }
        } catch {
            log.record(.notRead(place.pr, error))
            return .failed(error)
        }

        defer { ended() }
        let write: GitHubWrite =
            switch change {
            case .ready: .readyForReview(pr: node, click: click)
            case .edit(_, _, let text): .editComment(node, body: text, click: click)
            case .delete: .deleteComment(node, click: click)
            }
        var sent = Sent(change: change, at: now())
        do throws(GitHubError) {
            let answer = try await github.write(write)
            if Self.confirms(answer, write, change) { return end(place, .done(change)) }
        } catch {
            guard error.writeMayHaveHappened else {
                note(error, change, place.pr)
                return .failed(error)
            }
            sent.lost = error
        }
        inDoubt[place] = sent
        guard let result = await settle(place, sent) else {
            if let lost = sent.lost {
                note(lost, change, place.pr)
                inDoubt[place]?.isLogged = true
            }
            return .notConfirmed
        }
        return end(place, result)
    }

    private func note(_ error: GitHubError, _ change: OwnChange, _ pr: PRKey) {
        log.record(.notSent(change.task(pr), change.what, pr, error))
    }

    // GitHub's answer has what it made of it. A deleted comment has nothing to say, so there the
    // answer itself is it.
    private static func confirms(
        _ answer: Data, _ write: GitHubWrite, _ change: OwnChange
    ) -> Bool {
        switch change {
        case .ready: write.answerNode(answer)?["isDraft"] == .bool(false)
        case .edit(let id, _, let text):
            write.answerNode(answer).map {
                $0["id"]?.nodeID == id
                    && $0["body"]?.string.map { ReplyText.isSame($0, as: text) } == true
            } ?? false
        case .delete:
            write.mutation.flatMap {
                (try? JSONDecoder().decode(JSONValue.self, from: answer))?.object?["data"]?
                    .object?[$0]?.object
            } != nil
        }
    }

    private func look(
        _ pr: PRKey, _ change: OwnChange
    ) async throws(GitHubError) -> Sight {
        guard let id = change.comment else {
            guard case .ready(let asked) = change else { return .stopped(.notAllowed) }
            let now = try await draft(pr)
            if now.state != .open { return .stopped(.notOpen(now.state)) }
            if !now.isDraft { return .done }
            if !now.canChange { return .stopped(.notAllowed) }
            // It asks nobody you haven't seen the name of.
            if now.asked.map(Set.init) != asked.map(Set.init) {
                return .stopped(.asksOthers(now.asked))
            }
            return .open(now.id)
        }
        let comment = try await comments([id])[id]
        switch change {
        case .ready: return .stopped(.notAllowed)
        case .edit(_, let from, let to):
            guard let comment else { return .stopped(.gone) }
            if ReplyText.isSame(comment.body, as: to) { return .done }
            if !ReplyText.isSame(comment.body, as: from) { return .stopped(.changed(comment.body)) }
            return comment.canEdit ? .open(id) : .stopped(.notAllowed)
        case .delete(_, let text):
            guard let comment else { return .done }
            if !ReplyText.isSame(comment.body, as: text) { return .stopped(.changed(comment.body)) }
            return comment.canDelete ? .open(id) : .stopped(.notAllowed)
        }
    }

    // What became of the one in doubt, or nil while that's open.
    private func settle(_ place: Place, _ sent: Sent) async -> OwnChangeResult? {
        guard let sight = try? await look(place.pr, sent.change) else { return nil }
        switch sight {
        case .done: return .done(sent.change)
        // Another reviewer says nothing about what became of the one that went.
        case .stopped(.asksOthers), .open:
            let isOver = now().timeIntervalSince(sent.at) >= Submission.settleTime
            return isOver ? .notThere : nil
        case .stopped(let why): return why
        }
    }

    private func end(_ place: Place, _ result: OwnChangeResult) -> OwnChangeResult {
        let sent = inDoubt.removeValue(forKey: place)
        guard case .done(let change) = result else {
            // With no error, GitHub took it and doesn't show it.
            if let sent, !sent.isLogged {
                note(sent.lost ?? .unknownOutcome(""), sent.change, place.pr)
            }
            return result
        }
        log.worked(change.task(place.pr))
        let pr = place.pr.text
        switch change {
        case .ready: eventLine("Reviews: Marked \(pr) as ready for review.")
        case .edit: eventLine("Reviews: Changed a comment of yours on \(pr).")
        case .delete: eventLine("Reviews: Deleted a comment of yours on \(pr).")
        }
        return result
    }
}

extension OwnChange {
    fileprivate func task(_ pr: PRKey) -> LogTask {
        switch self {
        case .ready: .on(pr, "Marking it as ready")
        case .edit: .on(pr, "Changing a comment of yours")
        case .delete: .on(pr, "Deleting a comment of yours")
        }
    }

    // As in "GitHub didn't take the edit of a comment of owner/repo#7."
    fileprivate var what: String {
        switch self {
        case .ready: "“Ready for review”"
        case .edit: "the edit of a comment"
        case .delete: "the delete of a comment"
        }
    }
}
