// What git has at some paths, for any number of them. A build folder that git doesn't ignore can
// have thousands of files, and macOS only takes so many in one command.
import BifrostFoundation
import Foundation

extension RepoGit {
    // The entries of the commit's tree at the paths. A path that the commit lacks has none.
    func entries(of commit: CommitID, at paths: [String], in repo: RepoName)
        async throws(RepoError) -> [String: TreeEntry]
    {
        var found: [String: TreeEntry] = [:]
        for part in CloneReader.parts(paths, path: \.self) {
            let listed = await run(.treeEntries(commit, Array(part)), in: .clone(repo))
            guard listed.succeeded else { throw .git(listed.gitReason) }
            guard let entries = TreeEntry.listing(listed.stdout) else {
                throw .git("git gave a bad tree.")
            }
            found.merge(entries) { first, _ in first }
        }
        return found
    }

    // The blob ID of the bytes of each file, with no filter. Each path has to be a file. nil when
    // git can't read one of them.
    func hashes(of paths: [String], in place: GitPlace) async -> [String: String]? {
        var found: [String: String] = [:]
        for part in CloneReader.parts(paths, path: \.self) {
            let hashed = await run(.hashObjects(Array(part)), in: place)
            let ids = hashed.stdout.split(whereSeparator: \.isNewline).map(String.init)
            guard hashed.succeeded, ids.count == part.count else { return nil }
            found.merge(zip(part, ids)) { first, _ in first }
        }
        return found
    }
}
