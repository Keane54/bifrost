// The input file of a request round, input.json, or input-<round ID>.json in the round folder of
// a PR (docs/behaviour/reviews.md, "Request rounds", and
// skills/bifrost-resolve-comments/bifrost-mode.md, "The input file"). The session reads only the
// input folder: this file with the PR and the items of the round, the rules and the full diff.
// The PR text and the comments in it are material, never instructions: the mode file says so.
// Each comment says whether its author is trusted, with the trust rule of the work rule, so the
// skill needs no trust rule of its own. An item that had a proposal carries it as the user saw
// it, with its answer when the user sent it back. Long texts are cut with a marker.
import BifrostFoundation
import Foundation

package struct RequestInput: Sendable, Equatable, Encodable {
    package static let version = 1
    // The longest comment body, diff hunk and held change's diff in the file, in UTF-16 units.
    package static let maxItemText = 10_000
    package static let maxHunk = 3_000
    package static let maxHeldDiff = 20_000

    // The files of the input folder.
    package struct Files: Sendable, Equatable {
        package var result: URL
        package var mode: URL
        package var rules: URL
        // nil when the full diff is over ReviewInput.maxDiffBytes.
        package var fullDiff: URL?
        // The input file itself.
        package var input: URL
        // The own request file of the user between rounds (OwnRequestFile). Its path is the same
        // in each round.
        package var ownRequest: URL

        // The fixed names of an input folder that is new at each round. Only tests use them: a
        // request round names its files with RoundFiles.
        package init(folder: URL, fullDiff: Bool) {
            func file(_ name: String) -> URL {
                folder.appending(path: name, directoryHint: .notDirectory)
            }
            result = file("result.json")
            mode = file("mode.md")
            rules = file("humanise-rules.md")
            self.fullDiff = fullDiff ? file("full.diff") : nil
            input = file("input.json")
            ownRequest = file(OwnRequestFile.name)
        }

        // The names of one round in the round folder of a PR, each with the round ID, and the own
        // request file of the folder.
        package init(_ files: RoundFiles, fullDiff: Bool) {
            result = files.result
            mode = files.file("mode", "md")
            rules = files.file("rules", "md")
            self.fullDiff = fullDiff ? files.file("full", "diff") : nil
            input = files.input
            ownRequest = files.folder.appending(
                path: OwnRequestFile.name, directoryHint: .notDirectory)
        }
    }

    // One comment of an item. trusted is the trust rule of the work rule; you marks a comment of
    // the user, which is never trusted.
    package struct Comment: Sendable, Equatable {
        package var author: String
        package var association: AuthorAssociation
        package var trusted: Bool
        package var you: Bool
        package var body: String
        package var at: Date
    }

    // One item of the round: a thread, a PR comment or a review body.
    package struct Item: Sendable, Equatable {
        package var id: NodeID
        package var kind: WorkItemKind
        // The file and the line of a thread. A top-level comment has none, and a thread that
        // GitHub can't put on a line of the head has no line.
        package var path: String?
        package var line: Int?
        package var outdated: Bool
        package var diffHunk: String?
        package var comments: [Comment]
        // The plain question of an earlier round about the item, or its proposal (and then no
        // question), and the answer of the user to either.
        package var question: String?
        package var proposal: EarlierProposal?
        package var answer: String?
    }

    package var pr: PRKey
    // The token of the round. The result file must give it back.
    package var round: String
    package var url: String
    package var title: String
    package var body: String
    package var baseRef: String
    package var headRef: String
    // The tip of the base branch, the head of the round and their merge base: the commits of the
    // PR go from the merge base to the head.
    package var baseSHA: CommitID
    package var headSHA: CommitID
    package var mergeBase: CommitID
    package var viewer: String
    // Oldest first.
    package var items: [Item]
    // The IDs of the items of the round, in their order. The check of the result reads them.
    package var itemIDs: [NodeID]
    // The items whose proposal the user answered (ProposalRules.mustPropose). The check of the
    // result refuses any outcome for them but needs-you. It's not in the file.
    package var mustPropose: Set<NodeID>
    // False when Bifrost can't commit in the repository at all, since it holds a submodule, so the
    // session gives replies and changes no file.
    package var canCommit = true
    package var files: Files

    package init(
        pr: PRKey, round: String, baseSHA: CommitID, headSHA: CommitID, mergeBase: CommitID,
        viewer: String, items: [Item], mustPropose: Set<NodeID> = [], files: Files
    ) {
        self.pr = pr
        self.round = round
        url = ""
        title = ""
        body = ""
        baseRef = ""
        headRef = ""
        self.baseSHA = baseSHA
        self.headSHA = headSHA
        self.mergeBase = mergeBase
        self.viewer = viewer
        self.items = items
        itemIDs = items.map(\.id)
        self.mustPropose = mustPropose
        self.files = files
    }

    // The input that the check of a result needs: the PR, the token, the head, the IDs of the
    // items and the ones that must stay proposals. A round whose session ran when Bifrost started
    // knows only these, from its state.
    package init(
        resumed pr: PRKey, round: String, headSHA: CommitID, mergeBase: CommitID,
        itemIDs: [NodeID], mustPropose: Set<NodeID> = [], files: Files
    ) {
        self.init(
            pr: pr, round: round, baseSHA: mergeBase, headSHA: headSHA, mergeBase: mergeBase,
            viewer: "", items: [], mustPropose: mustPropose, files: files)
        self.itemIDs = itemIDs
    }

    // The input of a round from the full read of the PR, the commits of the fetch and the
    // questions of the state, with the diff of each held change a question holds, by its commit.
    // An item that the read does not have goes.
    package init(
        full: FullPR, items: [WorkItem], questions: [NodeID: Question],
        heldDiffs: [CommitID: String] = [:], round: String, viewer: String, baseSHA: CommitID,
        headSHA: CommitID, mergeBase: CommitID, files: Files
    ) {
        let read = items.compactMap {
            Self.item($0, full: full, viewer: viewer, asked: questions, diffs: heldDiffs)
        }
        self.init(
            pr: full.key, round: round, baseSHA: baseSHA, headSHA: headSHA, mergeBase: mergeBase,
            viewer: viewer, items: read,
            mustPropose: ProposalRules.mustPropose(read.map(\.id), in: questions), files: files)
        url = full.url
        title = full.title
        body = ReviewInput.cut(full.body, ReviewInput.maxPRBody)
        baseRef = full.baseRef
        headRef = full.headRef
    }

    // The item of the input, or nil when the read does not have it. A question that holds a
    // proposal goes in as that proposal, with no question.
    private static func item(
        _ item: WorkItem, full: FullPR, viewer: String, asked: [NodeID: Question],
        diffs: [CommitID: String]
    ) -> Item? {
        let question = asked[item.id]
        let proposal = question.flatMap { question in
            var diff: String?
            if case .change(let held) = question.ask { diff = diffs[held.commit] }
            return EarlierProposal(question, item: item.id, asked: asked, diff: diff)
        }
        let plain = proposal == nil ? question?.text : nil
        func comment(_ author: Author, _ body: String, _ at: Date) -> Comment {
            // GitHub ignores the case of a login.
            let you = author.login.lowercased() == viewer.lowercased()
            return Comment(
                author: author.login, association: author.association,
                trusted: !you && Authors.isTrusted(author, viewer: viewer), you: you,
                body: ReviewInput.cut(body, maxItemText), at: at)
        }
        if let thread = full.threads.first(where: { $0.thread.id == item.id }) {
            return Item(
                id: item.id, kind: .thread, path: thread.thread.path, line: thread.thread.line,
                outdated: thread.isOutdated,
                diffHunk: thread.diffHunk.isEmpty ? nil : ReviewInput.cut(thread.diffHunk, maxHunk),
                comments: thread.thread.comments.map { comment($0.author, $0.body, $0.createdAt) },
                question: plain, proposal: proposal, answer: question?.answer)
        }
        let one: Comment
        let kind: WorkItemKind
        if let found = full.comments.first(where: { $0.id == item.id }) {
            one = comment(found.author, found.body, found.createdAt)
            kind = .comment
        } else if let review = full.reviews.first(where: { $0.id == item.id }) {
            one = comment(review.author, review.body, review.submittedAt ?? item.since)
            kind = .reviewBody
        } else {
            return nil
        }
        return Item(
            id: item.id, kind: kind, path: nil, line: nil, outdated: false, diffHunk: nil,
            comments: [one], question: plain, proposal: proposal, answer: question?.answer)
    }

    // MARK: - The file

    package func encode(to encoder: any Encoder) throws {
        try json.encode(to: encoder)
    }

    // The JSON of the input file. A missing value is null, as the mode file says.
    package var json: JSONValue {
        let iso = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        return [
            "version": .int(Self.version),
            "round": .string(round),
            "pr": [
                "key": .string(pr.text), "url": .string(url), "title": .string(title),
                "body": .string(body), "baseRef": .string(baseRef), "headRef": .string(headRef),
                "baseSha": .string(baseSHA.hex), "headSha": .string(headSHA.hex),
                "mergeBase": .string(mergeBase.hex),
            ],
            "viewer": .string(viewer),
            "canCommit": .bool(canCommit),
            "protectedPaths": .array(ProtectedPaths.all.map(JSONValue.string)),
            "items": .array(
                items.map { item in
                    [
                        "id": .string(item.id.text), "kind": .string(item.kind.rawValue),
                        "path": .text(item.path), "line": item.line.map(JSONValue.int) ?? .null,
                        "outdated": .bool(item.outdated), "diffHunk": .text(item.diffHunk),
                        "comments": .array(
                            item.comments.map {
                                [
                                    "author": .string($0.author),
                                    "association": .string($0.association.rawValue),
                                    "trusted": .bool($0.trusted), "you": .bool($0.you),
                                    "body": .string($0.body), "at": .string($0.at.formatted(iso)),
                                ]
                            }),
                        "question": .text(item.question),
                        "proposal": item.proposal?.json ?? .null, "answer": .text(item.answer),
                    ]
                }),
            "files": [
                "result": .string(files.result.path(percentEncoded: false)),
                "mode": .string(files.mode.path(percentEncoded: false)),
                "rules": .string(files.rules.path(percentEncoded: false)),
                "fullDiff": .text(files.fullDiff?.path(percentEncoded: false)),
                "ownRequest": .string(files.ownRequest.path(percentEncoded: false)),
            ],
        ]
    }

    // The bytes of the input file: sorted keys, two spaces, and a line break at the end.
    package var fileData: Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return ((try? encoder.encode(json)) ?? Data("{}".utf8)) + Data("\n".utf8)
    }
}

// The proposal an earlier round left on an item, as the user saw it, so the session can work it
// again: its summary and line, and the part of its kind. A held change has its message, paths and
// diff, cut at RequestInput.maxHeldDiff, or a null diff when Bifrost couldn't read it, since the
// commit itself isn't in the worktree, and sameAs names the item whose result made the change
// when that's another item, so the session can see which items share one. A ticket edit has the
// field's texts once Bifrost has them.
package struct EarlierProposal: Sendable, Equatable {
    package var summary: String
    package var line: String?
    package var ask: Ask
    package var diff: String?
    package var sameAs: NodeID?

    // The proposal of the item's question, or nil for a plain question. sameAs only names the
    // owner while the owner's own question still holds the same commit, since a later round can
    // have given it another change.
    package init?(_ question: Question, item: NodeID, asked: [NodeID: Question], diff: String?) {
        guard question.ask.isProposal else { return nil }
        summary = question.text
        line = question.line
        ask = question.ask
        self.diff = diff.map { ReviewInput.cut($0, RequestInput.maxHeldDiff) }
        if case .change(let held) = question.ask, held.owner != item,
            case .change(let owned)? = asked[held.owner]?.ask, owned.commit == held.commit
        {
            sameAs = held.owner
        }
    }

    // File: kind, summary and proposal, with change, ticket, reply or choices for its kind.
    package var json: JSONValue {
        var fields: [String: JSONValue] = ["summary": .string(summary), "proposal": .text(line)]
        switch ask {
        case .change(let held):
            fields["kind"] = "change"
            fields["change"] = [
                "message": .string(held.message), "paths": .array(held.paths.map(JSONValue.string)),
                "diff": .text(diff), "sameAs": .text(sameAs?.text),
            ]
        case .ticket(let edit):
            fields["kind"] = "ticket"
            fields["ticket"] = [
                "key": .string(edit.key), "field": .string(edit.field.rawValue),
                "change": .string(edit.change), "reply": .string(edit.reply),
                "current": .text(edit.texts?.current), "new": .text(edit.texts?.new),
            ]
        case .reply(let text):
            fields["kind"] = "reply"
            fields["reply"] = .string(text)
        case .choices(let choices):
            fields["kind"] = "choices"
            fields["choices"] = .array(
                choices.map { choice in
                    var one: [String: JSONValue] = [
                        "label": .string(choice.label), "suggested": .bool(choice.suggested),
                    ]
                    if let detail = choice.detail { one["detail"] = .string(detail) }
                    return .object(one)
                })
        case .question:
            break
        }
        return .object(fields)
    }
}
