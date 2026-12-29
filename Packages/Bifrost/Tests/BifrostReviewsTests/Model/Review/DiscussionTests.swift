// What a round gets of everything said on the PR (docs/behaviour/reviews.md, "The discussion").
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@Suite("the discussion a round gets", .testTimeLimit)
struct DiscussionTests {
    private func time(_ seconds: Double) -> Date { Date(timeIntervalSince1970: seconds) }

    private func comment(
        _ id: String, _ login: String, _ body: String, at seconds: Double, edited: Double? = nil,
        isBot: Bool = false
    ) throws -> PRComment {
        PRComment(
            id: try ReviewData.node(id), databaseID: 1,
            author: Author(login: login, isBot: isBot, association: .none), body: body,
            createdAt: time(seconds), url: URL(string: "https://x/\(id)"),
            editedAt: edited.map(time))
    }

    private func talk(
        _ id: String, resolved: Bool = false, review: String? = nil, _ comments: [PRComment]
    ) throws -> FullThread {
        FullThread(
            thread: PRThread(
                id: try ReviewData.node(id), resolved: resolved, path: "src/a.swift", line: 12,
                reviewID: try review.map(ReviewData.node), comments: comments),
            isOutdated: false, diffHunk: "", viewerCanReply: true, side: .right)
    }

    private func review(_ id: String, _ login: String, _ state: ReviewState, _ body: String)
        throws -> PRReview
    {
        PRReview(
            id: try ReviewData.node(id), databaseID: 1,
            author: Author(login: login, isBot: false, association: .none), state: state,
            body: body, submittedAt: time(5), url: URL(string: "https://x/\(id)"))
    }

    private func pull(
        threads: [FullThread] = [], comments: [PRComment] = [], reviews: [PRReview] = []
    ) throws -> FullPR {
        FullPR(
            key: try ReviewData.pr(), author: "user-a", headSHA: try ReviewData.commit(),
            threads: threads, comments: comments, reviews: reviews)
    }

    @Test func eachTextSaysWhoseItIsAndWhetherItsNew() throws {
        let pr = try pull(
            threads: [
                try talk("T", [
                    try comment("1", "User-V", "Why?", at: 5),
                    try comment("2", "user-a", "Fixed.", at: 15),
                ])
            ],
            comments: [
                try comment("3", "build-bot", "81%", at: 5, edited: 15, isBot: true),
                try comment("4", "user-b", "Nice.", at: 5),
            ])
        let known = Discussion(pr, viewer: "user-v", read: time(10))
        let said = known.threads[0].comments
        #expect(said.map(\.by) == [.user, .author] && said.map(\.isNew) == [false, true])
        expectEqual(known.comments.map(\.said.by), [.bot, .other])
        expectEqual(known.comments.map(\.said.isNew), [true, false])
        // Nothing is new to one who has never read it.
        let first = Discussion(pr, viewer: "user-v", read: nil)
        let all = first.threads[0].comments + first.comments.map(\.said)
        expectEqual(all.filter(\.isNew).count, 0)
    }

    // Requested changes count without a text as well. A review that only holds comments on lines
    // says nothing more, and nobody else sees a pending one, so that's a part of your draft.
    @Test func aPendingReviewIsYourDraft() throws {
        let pr = try pull(
            threads: [
                try talk("T", review: "P", [try comment("1", "user-v", "Not yet.", at: 5)]),
                try talk("U", review: "C", [try comment("2", "user-b", "Sent.", at: 5)]),
            ],
            reviews: [
                try review("C", "user-b", .commented, ""),
                try review("R", "user-b", .changesRequested, ""),
                try review("P", "user-v", .pending, "Later."),
            ])
        let discussion = Discussion(pr, viewer: "user-v", read: nil)
        expectEqual(discussion.threads.map(\.url), ["https://x/2"])
        expectEqual(discussion.reviews.map(\.url), ["https://x/R"])
        var draft = ReviewDraft()
        draft.summary = "Mine."
        draft.replies = [
            DraftReply(
                conversation: try ReviewData.node("U"), lastSeen: time(5), text: "Yes.",
                finished: false)
        ]
        let unsent = pr.unsent(draft).object
        expectEqual(unsent?["summary"], "Mine.\n\nLater.")
        expectEqual(unsent?["comments"]?.array?.map { $0.object?["body"] }, ["Not yet."])
        expectEqual(unsent?["replies"], [["thread": "https://x/2", "body": "Yes."]])
    }

    // Past the limit only what's resolved and not new gives its first comment alone, and the whole
    // of it is in a file. Nothing goes without a word.
    @Test func aLongDiscussionIsShortenedAndKeptWhole() throws {
        let long = String(repeating: "a", count: Discussion.maxRemark + 1)
        func thread(_ id: String, resolved: Bool, at seconds: Double) throws -> FullThread {
            try talk(
                id, resolved: resolved,
                try (0..<6).map { try comment("\(id)\($0)", "user-b", long, at: seconds) })
        }
        let threads = [
            try thread("open", resolved: false, at: 5), try thread("old", resolved: true, at: 5),
            try thread("new", resolved: true, at: 15),
        ]
        let whole = Discussion(try pull(threads: threads), viewer: "user-v", read: time(10))
        let short = whole.short
        expectEqual(short.threads.map(\.comments.count), [6, 1, 6])
        expectEqual(short.threads.map(\.commentCount), [6, 6, 6])
        #expect(short.threads[0].comments[0].body.hasSuffix(ReviewInput.cutMarker))
        var input = try ReviewData.input()
        #expect(input.jsonFiles.count == 1)
        input = ReviewInput(
            context: ReviewContext(pr: input.pr, headSHA: input.headSHA), round: "t",
            viewer: "user-v", baseSHA: input.baseSHA, mergeBase: input.mergeBase,
            baseline: Baseline(kind: .first), discussion: whole, files: input.files,
            diff: input.diff)
        let file = try #require(input.jsonFiles.last)
        #expect(file.name == "discussion.json" && RoundFiles.isOwn(file.name))
        #expect(input.json.object?["files"]?.object?["discussion"] != .null)
        expectEqual(try JSONDecoder().decode(JSONValue.self, from: file.data), whole.json)
    }
}
