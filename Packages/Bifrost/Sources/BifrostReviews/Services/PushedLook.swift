// Where a commit is whose push a quit cut off: a CI fix or the merge of a conflict round
// (docs/behaviour/reviews.md, "A restart"). The branch as GitHub has it now decides, never the head
// of the read, which can be behind it. A commit that isn't there never got there, or somebody took
// it off again, and nothing tells those apart, so no caller pushes it again without a click.
import BifrostFoundation
import OSLog

enum PushedLook: Sendable, Equatable {
    // On the branch, as this commit.
    case yes(CommitID)
    case no
    // Bifrost can't look.
    case unknown
    // The PR isn't open and its branch is gone.
    case branchGone
}

extension Pusher {
    private static let lookLogger = Logger(bifrost: "reviews")

    // Look for the commit on the branch of the read. signed: GitHub's signed commit of the same
    // files on the head counts too, whatever the signing setting says today. A merge is never
    // signed.
    func look(for commit: CommitID, on head: CommitID, read: HeadRead, pr: PRKey, signed: Bool)
        async -> PushedLook
    {
        guard let target = PushTarget(read), !target.isFork else { return .unknown }
        do throws(PushRefusal) {
            let remote = try await fetchBranch(target.branch, pr: pr)
            if try await isAncestor(commit, of: remote, pr: pr) { return .yes(commit) }
            guard signed else { return .no }
            let tree = try await object(commit, pr: pr).tree
            let made = try await signedCommit(of: tree, on: head, remote: remote, pr: pr)
            return made.map(PushedLook.yes) ?? .no
        } catch {
            if case .deleted = error, read.state != .open { return .branchGone }
            Self.lookLogger.error(
                """
                Bifrost couldn't look for a commit on the branch of \(pr.text, privacy: .private). \
                \(error.detail ?? "", privacy: .private)
                """)
            return .unknown
        }
    }
}
