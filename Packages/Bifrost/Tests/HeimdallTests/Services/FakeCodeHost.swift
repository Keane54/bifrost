import BifrostTestSupport
import Foundation
import Synchronization
import Testing

@testable import Heimdall

// A code host that gives the answers a test scripts and records every call, so nothing above the
// code host ever reaches GitHub. A call nobody scripted gives badAnswer. hold(_:) makes every later
// call of one kind wait at a gate until the test opens it, and the call is recorded as it arrives,
// before the gate. It checks nothing itself, so a test can hand back bytes that don't match their
// digest.
final class FakeCodeHost: CodeHost {
    enum Call: Sendable, Equatable {
        case latestRelease(GitHubRepo)
        case commit(tag: String, repo: GitHubRepo)
        case download(assetID: Int, repo: GitHubRepo, limit: Int)
        case repoID(GitHubRepo)
    }

    enum Kind: Sendable, Hashable {
        case latestRelease, commit, download, repoID
    }

    private struct State {
        var release: Result<ReleaseInfo, ReleaseRefusal> = .failure(.badAnswer)
        var commits: [String: Result<String, ReleaseRefusal>] = [:]
        var downloads: [Int: Result<Data, ReleaseRefusal>] = [:]
        var repoID: Result<Int, ReleaseRefusal> = .failure(.badAnswer)
        var calls: [Call] = []
        var gates: [Kind: TestGate] = [:]
    }

    private let state = Mutex(State())

    // The answer to every latestRelease.
    var release: Result<ReleaseInfo, ReleaseRefusal> {
        get { state.withLock { $0.release } }
        set { state.withLock { $0.release = newValue } }
    }

    // Every call so far, in the order they arrived.
    var calls: [Call] { state.withLock { $0.calls } }

    // The answer to commit(of:) for this tag.
    func answer(commit: Result<String, ReleaseRefusal>, for tag: String) {
        state.withLock { $0.commits[tag] = commit }
    }

    // The answer to a download of the asset with this id.
    func answer(download: Result<Data, ReleaseRefusal>, for assetID: Int) {
        state.withLock { $0.downloads[assetID] = download }
    }

    // The answer to every repoID, whichever repo it names.
    func answer(repoID: Result<Int, ReleaseRefusal>) {
        state.withLock { $0.repoID = repoID }
    }

    // Holds every later call of the kind at the gate this gives back. The test opens it, and
    // calls openAll() in a defer so nothing waits after the test.
    func hold(_ kind: Kind) -> TestGate {
        let gate = TestGate()
        state.withLock { $0.gates[kind] = gate }
        return gate
    }

    func latestRelease(_ repo: GitHubRepo) async -> Result<ReleaseInfo, ReleaseRefusal> {
        let gate = arrive(.latestRelease(repo), kind: .latestRelease)
        await gate?.pass()
        return state.withLock { $0.release }
    }

    func commit(of tag: String, in repo: GitHubRepo) async -> Result<String, ReleaseRefusal> {
        let gate = arrive(.commit(tag: tag, repo: repo), kind: .commit)
        await gate?.pass()
        return state.withLock { $0.commits[tag] ?? .failure(.badAnswer) }
    }

    func download(
        _ asset: ReleaseAsset, in repo: GitHubRepo, limit: Int
    ) async -> Result<Data, ReleaseRefusal> {
        let gate = arrive(.download(assetID: asset.id, repo: repo, limit: limit), kind: .download)
        await gate?.pass()
        return state.withLock { $0.downloads[asset.id] ?? .failure(.badAnswer) }
    }

    func repoID(_ repo: GitHubRepo) async -> Result<Int, ReleaseRefusal> {
        let gate = arrive(.repoID(repo), kind: .repoID)
        await gate?.pass()
        return state.withLock { $0.repoID }
    }

    private func arrive(_ call: Call, kind: Kind) -> TestGate? {
        state.withLock { s in
            s.calls.append(call)
            return s.gates[kind]
        }
    }
}
