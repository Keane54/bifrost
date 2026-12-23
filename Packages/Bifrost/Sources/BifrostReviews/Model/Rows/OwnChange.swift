// The small things you can change about what's already on GitHub, each with a click of its own
// (docs/behaviour/reviews.md, "Small changes of your own"): your draft pull request becomes ready
// for review, and a comment you've sent gets other words or goes. OwnChanges does them.
import BifrostFoundation
import Foundation

package enum OwnChange: Sendable, Equatable {
    // asked: who the screen said is asked to review it. nil: it said that GitHub didn't tell.
    case ready(asked: [String]?)
    // from: what the comment said on the screen.
    case edit(NodeID, from: String, to: String)
    case delete(NodeID, text: String)

    package var comment: NodeID? {
        switch self {
        case .ready: nil
        case .edit(let id, _, _), .delete(let id, _): id
        }
    }
}

package enum OwnChangeResult: Sendable, Equatable {
    // GitHub has it like that.
    case done(OwnChange)
    // Nothing was sent, by this version or for this reason.
    case switchedOff
    case busy
    case notOpen(PRLifecycle)
    // The comment has gone.
    case gone
    // The comment says this by now, and not what was on the screen.
    case changed(String)
    // These people are asked by now, and not the ones on the screen.
    case asksOthers([String]?)
    case notAllowed
    // GitHub refused it, or couldn't be asked before anything went.
    case failed(GitHubError)
    // GitHub may have done it.
    case notConfirmed
    // That was in doubt, and after half a minute GitHub still has it as it was.
    case notThere

    // nil when it's done, as you can see that.
    package var message: String? {
        switch self {
        case .done: nil
        case .switchedOff: "This is off in this version."
        case .busy: UpdateHold.busy.message
        case .notOpen(.merged): "This pull request is merged."
        case .notOpen: "This pull request is closed."
        case .gone: "This comment was deleted on GitHub."
        case .changed: "This comment has changed on GitHub, so nothing was sent."
        case .asksOthers: "Who's asked to review has changed, so nothing was sent."
        case .notAllowed: "GitHub doesn't let you change this."
        case .failed(let error): error.message
        case .notConfirmed: "GitHub hasn't confirmed this yet."
        case .notThere: "This didn't reach GitHub. You can try again."
        }
    }
}

// Your pull request as Ready for review needs it.
package struct DraftNow: Sendable, Equatable {
    package var id: NodeID
    package var state: PRLifecycle
    package var isDraft: Bool
    package var canChange: Bool
    // Who's asked to review it. nil: GitHub didn't tell all of them.
    package var asked: [String]?

    package init(
        id: NodeID, state: PRLifecycle = .open, isDraft: Bool = true, canChange: Bool = true,
        asked: [String]? = []
    ) {
        self.id = id
        self.state = state
        self.isDraft = isDraft
        self.canChange = canChange
        self.asked = asked
    }

    package static func decode(_ data: Data) -> Result<DraftNow, GitHubError> {
        let answer = (try? JSONDecoder().decode(JSONValue.self, from: data))?.object
        let pull = answer?["data"]?.object?["repository"]?.object?["pullRequest"]?.object
        guard let pull, let id = pull["id"]?.nodeID,
            let state = pull["state"]?.string.flatMap(PRLifecycle.init(rawValue:)),
            let isDraft = pull["isDraft"]?.flag, let canChange = pull["viewerCanUpdate"]?.flag
        else { return .failure(.badAnswer) }
        return .success(
            DraftNow(
                id: id, state: state, isDraft: isDraft, canChange: canChange,
                asked: asked(pull["reviewRequests"]?.object)))
    }

    private static func asked(_ requests: [String: JSONValue]?) -> [String]? {
        guard let nodes = requests?["nodes"]?.array,
            requests?["totalCount"]?.wholeNumber == nodes.count
        else { return nil }
        let names = nodes.compactMap { node -> String? in
            let one = node.object?["requestedReviewer"]?.object
            return one?["login"]?.string ?? one?["slug"]?.string
        }
        return names.count == nodes.count ? names : nil
    }
}

// A comment of a conversation as GitHub has it now, with what you may do about it.
package struct SentComment: Sendable, Equatable {
    package var id: NodeID
    package var body: String
    package var canEdit: Bool
    package var canDelete: Bool

    package init(id: NodeID, body: String, canEdit: Bool = true, canDelete: Bool = true) {
        self.id = id
        self.body = body
        self.canEdit = canEdit
        self.canDelete = canDelete
    }

    // Only one of your own that's been sent. Somebody who runs the repository may change
    // everybody's, and Bifrost doesn't offer that.
    init?(_ value: JSONValue) {
        guard let fields = value.object, let id = fields["id"]?.nodeID,
            let body = fields["body"]?.string, let state = fields["state"]?.string,
            let isYours = fields["viewerDidAuthor"]?.flag,
            let canEdit = fields["viewerCanUpdate"]?.flag,
            let canDelete = fields["viewerCanDelete"]?.flag
        else { return nil }
        let isSent = isYours && state == "SUBMITTED"
        self.init(
            id: id, body: body, canEdit: isSent && canEdit, canDelete: isSent && canDelete)
    }

    // The comments by their ID. One that's gone isn't there, and only NOT_FOUND says that it has:
    // with any other error GitHub just didn't say.
    package static func decode(_ data: Data) -> Result<[NodeID: SentComment], GitHubError> {
        let answer = (try? JSONDecoder().decode(JSONValue.self, from: data))?.object
        let errors = answer?["errors"]?.array ?? []
        guard let nodes = answer?["data"]?.object?["nodes"]?.array,
            errors.allSatisfy({ $0.object?["type"]?.string == "NOT_FOUND" })
        else { return .failure(.badAnswer) }
        var comments: [NodeID: SentComment] = [:]
        for node in nodes where node != .null {
            guard let comment = SentComment(node) else { return .failure(.badAnswer) }
            comments[comment.id] = comment
        }
        return .success(comments)
    }
}
