import Foundation

// Where a module's releases come from. GitHubWeb reads public repos over plain HTTPS, GitHubCLI
// reads through the user's gh login, and GitHubReleases puts the two together in the order the
// install dialog promises. A test gives a fake.
package protocol CodeHost: Sendable {
    // The repo's latest release, with the module's two files and their digests.
    func latestRelease(_ repo: GitHubRepo) async -> Result<ReleaseInfo, ReleaseRefusal>
    // The 40-hex commit a tag points at, through an annotated tag when it's one.
    func commit(of tag: String, in repo: GitHubRepo) async -> Result<String, ReleaseRefusal>
    // One of the release's files, no bigger than limit and matching its digest.
    func download(
        _ asset: ReleaseAsset, in repo: GitHubRepo, limit: Int
    ) async -> Result<Data, ReleaseRefusal>
    // The repo's numeric id, which stays with it through a rename or a move, so an installed
    // module can tell its own repo from another that takes the name later.
    func repoID(_ repo: GitHubRepo) async -> Result<Int, ReleaseRefusal>
}

// A path of GitHub's API, such as repos/owner/name/releases/latest, with no leading slash. Each
// segment is percent-encoded on its own, so a tag can't add a segment or a query to the path.
struct GitHubPath: Sendable, Equatable {
    let encoded: String

    private init(_ segments: [String]) {
        encoded = segments.map(Self.percentEncoded).joined(separator: "/")
    }

    static func repo(_ repo: GitHubRepo) -> GitHubPath {
        GitHubPath(["repos", repo.owner, repo.name])
    }

    static func latestRelease(_ repo: GitHubRepo) -> GitHubPath {
        GitHubPath(["repos", repo.owner, repo.name, "releases", "latest"])
    }

    static func tagRef(_ tag: String, in repo: GitHubRepo) -> GitHubPath {
        GitHubPath(["repos", repo.owner, repo.name, "git", "ref", "tags", tag])
    }

    static func tagObject(_ sha: String, in repo: GitHubRepo) -> GitHubPath {
        GitHubPath(["repos", repo.owner, repo.name, "git", "tags", sha])
    }

    static func asset(_ id: Int, in repo: GitHubRepo) -> GitHubPath {
        GitHubPath(["repos", repo.owner, repo.name, "releases", "assets", String(id)])
    }

    // Every byte but the unreserved ones (letters, digits, "-", ".", "_" and "~") becomes %XX. A
    // segment that's only dots would still step up a level, so its dots are encoded too.
    private static func percentEncoded(_ segment: String) -> String {
        let digits = Array("0123456789ABCDEF".unicodeScalars)
        let onlyDots = segment.utf8.allSatisfy { $0 == UInt8(ascii: ".") }
        var text = String.UnicodeScalarView()
        for byte in segment.utf8 {
            if isUnreserved(byte) && !(onlyDots && byte == UInt8(ascii: ".")) {
                text.append(Unicode.Scalar(byte))
            } else {
                text.append(contentsOf: ["%", digits[Int(byte >> 4)], digits[Int(byte & 0x0f)]])
            }
        }
        return String(text)
    }

    private static func isUnreserved(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
            || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
            || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
            || [UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"), UInt8(ascii: "~")]
                .contains(byte)
    }
}

// What one read of the API gave, whichever way it went.
enum GitHubRead: Sendable, Equatable {
    case body(Data)
    case notFound, rateLimited, tooLarge, offline, badAnswer
}

// Whether a read wants GitHub's JSON or a file's own bytes.
enum GitHubReadKind: Sendable, Equatable {
    case json, file
}

// One way to read GitHub's API: HTTPS for GitHubWeb, gh api for GitHubCLI. notFound is what a 404
// means through it, since only the HTTPS one can say that signing in to gh might help.
protocol GitHubTransport: Sendable {
    var notFound: ReleaseRefusal { get }
    func read(_ path: GitHubPath, as kind: GitHubReadKind, limit: Int) async -> GitHubRead
}

// The steps of every release read, written once over a transport, so HTTPS and gh tell a repo
// with no release from a missing one the same way and peel a tag the same way.
struct ReleaseFlow: Sendable {
    // An annotated tag can point at another tag, and GitHub's own tags never nest deeper than
    // this, so a longer chain isn't one Bifrost follows.
    static let tagLevels = 2

    let transport: any GitHubTransport
    let limits: InstallLimits

    // The latest release, and on a 404 a look at the repo itself: there, it has no release yet,
    // and not there, it's private or missing.
    func latestRelease(_ repo: GitHubRepo) async -> Result<ReleaseInfo, ReleaseRefusal> {
        let path = GitHubPath.latestRelease(repo)
        switch await transport.read(path, as: .json, limit: limits.releaseBytes) {
        case .body(let data):
            return ReleaseInfo.parse(data, limits: limits)
        case .notFound:
            // The repo's own answer is only checked for its status, under the release cap.
            let repoAnswer = await transport.read(
                .repo(repo), as: .json, limit: limits.releaseBytes)
            if case .body = repoAnswer { return .failure(.noRelease) }
            return .failure(refusal(repoAnswer, kind: .json))
        case let other:
            return .failure(refusal(other, kind: .json))
        }
    }

    // The tag's ref, then each annotated tag it points through, to the commit underneath.
    func commit(of tag: String, in repo: GitHubRepo) async -> Result<String, ReleaseRefusal> {
        var path = GitHubPath.tagRef(tag, in: repo)
        for _ in 0...Self.tagLevels {
            let read = await transport.read(path, as: .json, limit: limits.tagRefBytes)
            guard case .body(let data) = read else { return .failure(refusal(read, kind: .json)) }
            switch TagTarget.parse(data) {
            case .commit(let sha): return .success(sha)
            case .tag(let sha): path = .tagObject(sha, in: repo)
            case nil: return .failure(.badAnswer)
            }
        }
        return .failure(.badAnswer)
    }

    // The id from GitHub's answer for the repo itself, read under the release cap.
    func repoID(_ repo: GitHubRepo) async -> Result<Int, ReleaseRefusal> {
        let read = await transport.read(.repo(repo), as: .json, limit: limits.releaseBytes)
        guard case .body(let data) = read else { return .failure(refusal(read, kind: .json)) }
        guard let id = RepoAnswer.id(data, limits: limits) else { return .failure(.badAnswer) }
        return .success(id)
    }

    // The file's bytes. The cap is on the bytes that came, never on the size GitHub listed, and
    // they go nowhere until they hash to the digest the release gave.
    func download(
        _ asset: ReleaseAsset, in repo: GitHubRepo, limit: Int
    ) async -> Result<Data, ReleaseRefusal> {
        let read = await transport.read(.asset(asset.id, in: repo), as: .file, limit: limit)
        guard case .body(let data) = read else { return .failure(refusal(read, kind: .file)) }
        guard data.count <= limit else { return .failure(.tooLarge) }
        guard ModuleCode.sha256(of: data) == asset.sha256 else {
            return .failure(.checksumMismatch)
        }
        return .success(data)
    }

    // A read that gave no body as a refusal. JSON over its cap isn't one of GitHub's answers, but
    // a file over its cap is a module that's too big.
    private func refusal(_ read: GitHubRead, kind: GitHubReadKind) -> ReleaseRefusal {
        switch read {
        case .notFound: transport.notFound
        case .rateLimited: .rateLimited
        case .tooLarge: kind == .file ? .tooLarge : .badAnswer
        case .offline: .offline
        case .body, .badAnswer: .badAnswer
        }
    }
}
