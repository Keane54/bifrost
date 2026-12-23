// The draft form of the Review panel (docs/behaviour/reviews.md, "The Review panel"): a pending
// review that an older Bifrost left on GitHub, as GitHub gives it (DraftRead), its comments in the
// panel (ShownComment), and the checks and the guard of its one write, the delete. Bifrost never
// edits, submits or adds to a pending review.
import BifrostFoundation
import Foundation

// The draft review as GitHub gives it (DraftQueries.draft).
package struct DraftRead: Sendable, Equatable {
    package struct Comment: Sendable, Equatable {
        package var id: NodeID
        package var path: String
        // The line, or the original line for a comment on an outdated diff.
        package var line: Int?
        package var startLine: Int?
        // The diff hunk of the comment, as GitHub gives it.
        package var hunk: String
        package var body: String

        package init(
            id: NodeID, path: String, line: Int?, startLine: Int? = nil, hunk: String = "",
            body: String
        ) {
            self.id = id
            self.path = path
            self.line = line
            self.startLine = startLine
            self.hunk = hunk
            self.body = body
        }
    }

    package var id: NodeID
    package var state: ReviewState?
    package var body: String
    package var commit: CommitID?
    // True when the viewer wrote the review.
    package var mine: Bool
    package var comments: [Comment]
    // True when the review has more comments than the read gets (DraftEdits.maxComments).
    package var truncated: Bool

    package init(
        id: NodeID, state: ReviewState?, body: String, commit: CommitID?, mine: Bool,
        comments: [Comment], truncated: Bool = false
    ) {
        self.id = id
        self.state = state
        self.body = body
        self.commit = commit
        self.mine = mine
        self.comments = comments
        self.truncated = truncated
    }

    // One page of the read: the review with the comments of the page, and the cursor of the next
    // page. An answer with errors fails, also next to data, and a node that is not a review is a
    // bad answer. A comment with no ID is left out.
    package static func page(_ data: Data) -> Result<(draft: DraftRead, next: String?), GitHubError>
    {
        ReviewAnswer.fields(of: data).flatMap { fields in
            guard let node = fields["node"]?.object,
                let id = node["id"]?.string.flatMap(NodeID.init)
            else { return .failure(.badAnswer) }
            let comments = node["comments"].nodes.compactMap { item -> Comment? in
                guard let comment = item["id"]?.string.flatMap(NodeID.init) else { return nil }
                return Comment(
                    id: comment, path: item["path"]?.string ?? "",
                    line: item["line"]?.wholeNumber ?? item["originalLine"]?.wholeNumber,
                    startLine: item["startLine"]?.wholeNumber
                        ?? item["originalStartLine"]?.wholeNumber,
                    hunk: item["diffHunk"]?.string ?? "", body: item["body"]?.string ?? "")
            }
            let draft = DraftRead(
                id: id, state: node["state"]?.string.flatMap(ReviewState.init(rawValue:)),
                body: node["body"]?.string ?? "",
                commit: node["commit"]?.object?["oid"]?.string.flatMap(CommitID.init),
                mine: node["viewerDidAuthor"] == .bool(true), comments: comments)
            return .success((draft, ReviewAnswer.cursor(node["comments"])))
        }
    }
}

// One comment of the draft in the panel.
package struct ShownComment: Sendable, Equatable, Identifiable {
    package let id: NodeID
    package let path: String
    package let line: Int?
    package let startLine: Int?
    // The last lines of the diff hunk of the comment (DraftEdits.lastLines).
    package let hunk: [String]
    // True when Bifrost has no record of the comment, so the user may have added it on GitHub.
    package let yours: Bool
    package let text: String

    package init(
        id: NodeID, path: String, line: Int?, startLine: Int? = nil, hunk: [String] = [],
        yours: Bool = false, text: String
    ) {
        self.id = id
        self.path = path
        self.line = line
        self.startLine = startLine
        self.hunk = hunk
        self.yours = yours
        self.text = text
    }

    // The place of the comment: "src/a.swift line 12", "src/a.swift lines 10-12", or the path.
    package var place: String {
        guard let line else { return path }
        if let startLine, startLine != line { return "\(path) lines \(startLine)-\(line)" }
        return "\(path) line \(line)"
    }
}

// Why the draft form couldn't show or delete the draft, or why Bifrost doesn't know whether GitHub
// deleted it. Each text is friendly and plain, for the error line of the panel.
package enum DraftRefusal: Error, Sendable, Equatable {
    // The row doesn't offer the draft now (a round runs, the mark changed, Reviews is off), or
    // the panel didn't open this draft.
    case notOffered
    // Another action of the panel runs now. This one sent nothing.
    case busy
    // gh is signed in to another account than the one the last poll was for.
    case otherAccount
    case closed
    case ownPR
    case gone
    case otherCommit
    case tooMany
    // The draft changed on GitHub after the panel opened.
    case edited
    // The guard refused the write. Nothing was sent.
    case guardRefused
    case readFailed(GitHubError)
    case discardFailed
    case discardUnknown
    // The write didn't go, for a reason of gh (not installed, not logged in, ...).
    case notChanged(GitHubError)

    // True when GitHub can have deleted the draft. A poll then shows the true state.
    package var mayHaveChanged: Bool { self == .discardUnknown }

    package var message: String {
        switch self {
        case .notOffered:
            "You can't change this pending review right now. The row in the Reviews panel shows "
                + "why."
        case .busy:
            "Bifrost is still working on this pending review. Wait for it to finish, then try "
                + "again."
        case .otherAccount: ApproveRefusal.otherAccount.message
        case .closed:
            "This pull request is closed or merged, so Bifrost didn't change the pending review."
        case .ownPR: "This is your own pull request, so Bifrost didn't change the pending review."
        case .gone:
            "Bifrost couldn't find this pending review on GitHub, so it didn't change anything. It "
                + "may have been submitted or deleted."
        case .otherCommit:
            "This pending review is on another commit than Bifrost expected. Check it on GitHub."
        case .tooMany:
            "This pending review has more comments than Bifrost can show. Finish it on GitHub."
        case .edited:
            "The pending review changed on GitHub after you opened it, so Bifrost didn't delete "
                + "it. Load the new version to check it first."
        case .guardRefused:
            "Bifrost stopped this because the pending review didn't match. Nothing was deleted."
        case .readFailed(let error):
            "Bifrost couldn't load this pending review from GitHub, so it stopped there. "
                + "\(error.message)"
        case .discardFailed:
            "GitHub didn't delete the pending review. The Event log has the details."
        case .discardUnknown:
            "Bifrost couldn't tell if GitHub deleted the pending review. Click Refresh to check."
        case .notChanged(let error): "Bifrost couldn't change the pending review. \(error.message)"
        }
    }
}

package enum DraftEdits {
    // The most comments that the panel reads, in pages of pageSize.
    package static let maxComments = 300
    package static let pageSize = 100
    // The last lines of a diff hunk that the panel shows, and the longest line in characters.
    static let hunkLines = 4
    static let hunkWidth = 300

    // The fresh check of the PR before the draft shows or goes: the reason to stop, or nil. The
    // head can have moved: the draft stays on the commit it was made on.
    package static func refusal(
        _ fresh: FreshPR, viewer: String, mark: RecommendationMark
    ) -> DraftRefusal? {
        if fresh.account.lowercased() != viewer.lowercased() { return .otherAccount }
        if fresh.state != .open { return .closed }
        if fresh.author.lowercased() == viewer.lowercased() { return .ownPR }
        // The read gives only pending reviews, so a draft that isn't pending is missing.
        guard let pending = fresh.pending, pending.id == mark.reviewID else { return .gone }
        return pending.commit == mark.headSHA ? nil : .otherCommit
    }

    // The check of the read of the draft: the review of the mark, pending, by the viewer, on the
    // reviewed commit, with all its comments.
    package static func problem(_ draft: DraftRead, mark: RecommendationMark) -> DraftRefusal? {
        guard draft.id == mark.reviewID, draft.state == .pending, draft.mine else { return .gone }
        if draft.commit != mark.headSHA { return .otherCommit }
        return draft.truncated ? .tooMany : nil
    }

    // The comments of the panel, in the order of GitHub. A saved draft text for the review
    // (DraftRecord) with the same path and line makes one comment the agent's; each other comment
    // is one that the user added on GitHub, as far as Bifrost knows.
    package static func comments(_ draft: DraftRead, drafts: [DraftRecord]) -> [ShownComment] {
        var claude = drafts.filter { $0.reviewID == draft.id && !$0.path.isEmpty }
        return draft.comments.map { comment in
            let index = claude.firstIndex { $0.path == comment.path && $0.line == comment.line }
            if let index { claude.remove(at: index) }
            return ShownComment(
                id: comment.id, path: comment.path, line: comment.line,
                startLine: comment.startLine, hunk: lastLines(comment.hunk), yours: index == nil,
                text: comment.body)
        }
    }

    // The last hunkLines lines of a diff hunk, each one cut to hunkWidth characters.
    static func lastLines(_ hunk: String) -> [String] {
        guard !hunk.isEmpty else { return [] }
        let lines = hunk.replacing("\r\n", with: "\n").replacing("\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: false)
        return lines.suffix(hunkLines).map { String($0.prefix(hunkWidth)) }
    }

    // The one write, or nil when the guard refuses it: the delete of the pending review of the
    // mark, on the PR of the row (the key of the address that GitHub gave) and on its own commit.
    package static func discard(
        _ fresh: FreshPR, pr: PRKey, mark: RecommendationMark, click: UserClick
    ) -> GitHubWrite? {
        guard fresh.key == pr, let review = mark.reviewID, let pending = fresh.pending,
            pending.id == review, pending.commit == mark.headSHA
        else { return nil }
        return .discardDraft(review: review, click: click)
    }

    // The refusal of a delete that failed. One that GitHub can have made is unknown, and Bifrost
    // never sends it again by itself. A refusal of GitHub with its text goes to the Event log.
    package static func failure(_ error: GitHubError) -> DraftRefusal {
        if error.writeMayHaveHappened { return .discardUnknown }
        if case .refused(let line) = error, !line.isEmpty { return .discardFailed }
        return .notChanged(error)
    }
}
