// GitHub's releases through gh api. Safety: gh here is a shell script in the test's folder that
// answers from files the test writes, with HOME set to a test home, so the real gh never runs and
// nothing reaches GitHub.
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

private let api = "repos/example-owner/demo-module"
private let tagSha = String(repeating: "abcdef0123", count: 4)
private let commitSha = String(repeating: "0123456789", count: 4)
private let pinned = ["api", "--hostname", "github.com"]
private let notFoundText = "gh: Not Found (HTTP 404)\n"

// A stand-in for gh. Each call appends its arguments (tab-separated), its HOME and the folder it
// runs in to files in the test's folder, then answers from answers/<key>: .out goes to stdout,
// .err to stderr, .code is the exit code, .sleep makes it hang and .delay holds the seconds it
// waits before it answers. A call with no answer fails.
private struct FakeGH {
    let folder: TemporaryFolder
    let path: String
    let home: String
    let work: URL

    init(in folder: TemporaryFolder) throws {
        self.folder = folder
        path = folder.appending("gh")
        home = folder.appending("home")
        work = folder.url.appending(path: "work", directoryHint: .isDirectory)
        for name in ["home", "work", "answers"] {
            try FileManager.default.createDirectory(
                atPath: folder.appending(name), withIntermediateDirectories: true)
        }
        let script = """
            #!/bin/sh
            folder='\(folder.path)'
            for a in "$@"; do printf '%s\\t' "$a"; done >> "$folder/calls"
            printf '\\n' >> "$folder/calls"
            printf '%s\\n' "$HOME" >> "$folder/homes"
            pwd -P >> "$folder/dirs"
            answer="$folder/answers/$(printf '%s' "$*" | tr ' /:' '___')"
            [ -f "$answer.sleep" ] && exec /bin/sleep 30
            [ -f "$answer.delay" ] && /bin/sleep "$(cat "$answer.delay")"
            [ -f "$answer.err" ] && cat "$answer.err" >&2
            [ -f "$answer.out" ] && cat "$answer.out"
            [ -f "$answer.code" ] && exit "$(cat "$answer.code")"
            [ -f "$answer.out" ] || { echo "no answer for $*" >&2; exit 9; }
            exit 0

            """
        try script.write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
    }

    // gh as the app would run it, from this script or another path.
    func command(at executable: String? = nil) -> GHCommand {
        GHCommand(
            path: executable ?? path, environment: ["PATH": "/usr/bin:/bin", "HOME": home],
            folder: work, runner: ProcessRunner())
    }

    // The answer to one call. Any earlier answer to it goes first.
    func answer(
        _ arguments: [String], out: Data? = nil, err: String? = nil, code: Int32? = nil,
        sleeps: Bool = false, delay: Int? = nil
    ) throws {
        let key = String(arguments.joined(separator: " ").map { " /:".contains($0) ? "_" : $0 })
        let base = folder.appending("answers/\(key)")
        for suffix in [".out", ".err", ".code", ".sleep", ".delay"] {
            try? FileManager.default.removeItem(atPath: base + suffix)
        }
        if let out { try out.write(to: URL(filePath: base + ".out")) }
        if let err { try Data(err.utf8).write(to: URL(filePath: base + ".err")) }
        if let code { try Data("\(code)".utf8).write(to: URL(filePath: base + ".code")) }
        if sleeps { try Data().write(to: URL(filePath: base + ".sleep")) }
        if let delay { try Data("\(delay)".utf8).write(to: URL(filePath: base + ".delay")) }
    }

    func json(_ path: String, _ out: String) throws {
        try answer(pinned + [path], out: Data(out.utf8))
    }

    func notFound(_ arguments: [String]) throws {
        let body = Data(#"{"message":"Not Found"}"#.utf8)
        try answer(arguments, out: body, err: notFoundText, code: 1)
    }

    // Every call's arguments so far. Each line ends with a tab, so its last field is empty.
    var calls: [[String]] {
        lines("calls").map { line in
            line.split(separator: "\t", omittingEmptySubsequences: false).dropLast()
                .map(String.init)
        }
    }

    var homes: [String] { lines("homes") }
    var dirs: [String] { lines("dirs") }

    private func lines(_ name: String) -> [String] {
        guard let data = FileManager.default.contents(atPath: folder.appending(name)) else {
            return []
        }
        return String(decoding: data, as: UTF8.self).components(separatedBy: "\n").dropLast()
    }
}

private func cli(_ gh: FakeGH, limits: InstallLimits = .standard) -> GitHubCLI {
    let command = gh.command()
    return GitHubCLI(gh: { command }, limits: limits)
}

private let demoRepo = GitHubRepo.parse("example-owner/demo-module")

private func asset(_ bytes: Data) -> ReleaseAsset {
    ReleaseAsset(id: 12, name: "module.js", size: bytes.count, sha256: ModuleCode.sha256(of: bytes))
}

private func target(_ type: String, _ sha: String) -> String {
    #"{"object":{"type":"\#(type)","sha":"\#(sha)"}}"#
}

private let manifestHash = String(repeating: "0123456789abcdef", count: 4)

private func releaseJSON(code: ReleaseAsset) -> String {
    """
    {"tag_name":"v1.2.0","body":null,"assets":[
    {"id":11,"name":"bifrost-module.json","size":10,"digest":"sha256:\(manifestHash)"},
    {"id":12,"name":"module.js","size":\(code.size),"digest":"sha256:\(code.sha256)"}]}
    """
}

@Suite("GitHub CLI", .testTimeLimit)
struct GitHubCLITests {
    // Every call is gh api pinned to github.com with the path, the download asks for the file's
    // bytes, and the login is gh auth status for github.com. Each runs with the test's HOME in
    // gh's own folder.
    @Test func theCallsAreExactlyThese() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let gh = try FakeGH(in: folder)
        let repo = try #require(demoRepo)
        let bytes = Data("export default {}\n".utf8)
        let download = [
            "api", "--hostname", "github.com", "-H", "Accept:application/octet-stream",
            "\(api)/releases/assets/12",
        ]
        try gh.json("\(api)/releases/latest", releaseJSON(code: asset(bytes)))
        try gh.json("\(api)/git/ref/tags/v1.2.0", target("tag", tagSha))
        try gh.json("\(api)/git/tags/\(tagSha)", target("commit", commitSha))
        try gh.answer(download, out: bytes)
        try gh.answer(["auth", "status", "--hostname", "github.com"], code: 0)
        let host = cli(gh)
        try await expectEqual(host.latestRelease(repo).get().tag, "v1.2.0")
        await expectEqual(host.commit(of: "v1.2.0", in: repo), .success(commitSha))
        await expectEqual(host.download(asset(bytes), in: repo, limit: 100), .success(bytes))
        await expectEqual(host.login(), .signedIn)
        expectEqual(
            gh.calls,
            [
                pinned + ["\(api)/releases/latest"],
                pinned + ["\(api)/git/ref/tags/v1.2.0"],
                pinned + ["\(api)/git/tags/\(tagSha)"],
                download,
                ["auth", "status", "--hostname", "github.com"],
            ])
        expectEqual(gh.homes, Array(repeating: gh.home, count: 5))
        expectEqual(gh.dirs, Array(repeating: folder.realPath + "/work", count: 5))
    }

    // M4: through gh the repo's id comes from gh api on the repo's own path, pinned to
    // github.com, and gh's 404 says the user's login can't see the repo either.
    @Test func repoIDReadsTheNumericID() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let gh = try FakeGH(in: folder)
        let repo = try #require(demoRepo)
        try gh.json(api, #"{"id":1296269,"private":true,"owner":{"id":42}}"#)
        await expectEqual(cli(gh).repoID(repo), .success(1_296_269))
        expectEqual(gh.calls, [pinned + [api]])
        try gh.json(api, #"{"private":true}"#)
        await expectEqual(cli(gh).repoID(repo), .failure(.badAnswer))
        try gh.notFound(pinned + [api])
        await expectEqual(cli(gh).repoID(repo), .failure(.notFoundWithGh))
    }

    // A download comes back exactly as gh wrote it, even where it isn't valid UTF-8.
    @Test func aDownloadKeepsItsBytes() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let gh = try FakeGH(in: folder)
        let repo = try #require(demoRepo)
        var bytes = Data("caf\u{E9} \u{1F469}\u{200D}\u{1F4BB}\n".utf8)
        bytes.append(contentsOf: [0xFF, 0x00, 0x80])
        try gh.answer(
            [
                "api", "--hostname", "github.com", "-H", "Accept:application/octet-stream",
                "\(api)/releases/assets/12",
            ],
            out: bytes)
        await expectEqual(cli(gh).download(asset(bytes), in: repo, limit: 100), .success(bytes))
    }

    // Through gh a 404 means the user's own login can't see it, for the repo, a tag and a file.
    @Test func anHTTP404IsNotFoundWithGh() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let gh = try FakeGH(in: folder)
        let repo = try #require(demoRepo)
        let download = [
            "api", "--hostname", "github.com", "-H", "Accept:application/octet-stream",
            "\(api)/releases/assets/12",
        ]
        for call in [
            pinned + ["\(api)/releases/latest"], pinned + [api],
            pinned + ["\(api)/git/ref/tags/v1.2.0"], download,
        ] {
            try gh.notFound(call)
        }
        let host = cli(gh)
        let code = asset(Data("x".utf8))
        await expectEqual(host.latestRelease(repo), .failure(.notFoundWithGh))
        await expectEqual(host.commit(of: "v1.2.0", in: repo), .failure(.notFoundWithGh))
        await expectEqual(host.download(code, in: repo, limit: 100), .failure(.notFoundWithGh))
    }

    // R14: a private repo the login can see, with nothing released yet, says so.
    @Test func aPrivateRepoWithNoReleaseSaysSo() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let gh = try FakeGH(in: folder)
        let repo = try #require(demoRepo)
        try gh.notFound(pinned + ["\(api)/releases/latest"])
        try gh.json(api, #"{"private":true}"#)
        await expectEqual(cli(gh).latestRelease(repo), .failure(.noRelease))
        expectEqual(gh.calls, [pinned + ["\(api)/releases/latest"], pinned + [api]])
    }

    // gh that hangs past the time limit is offline, and any other failure is a bad answer, with
    // none of gh's stderr in the refusal.
    @Test func aTimeoutIsOfflineAndAnyOtherFailureIsABadAnswer() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let gh = try FakeGH(in: folder)
        let repo = try #require(demoRepo)
        var limits = InstallLimits.standard
        limits.requestTimeout = .milliseconds(500)
        let host = cli(gh, limits: limits)
        try gh.answer(pinned + ["\(api)/releases/latest"], sleeps: true)
        await expectEqual(host.latestRelease(repo), .failure(.offline))
        // The failure that isn't a timeout runs with the standard timeout, as only starting the
        // fake gh can take longer than the short one on a busy Mac, which would read as offline.
        try gh.answer(
            pinned + ["\(api)/releases/latest"], err: "gh: Server Error (HTTP 500)\n", code: 1)
        await expectEqual(cli(gh).latestRelease(repo), .failure(.badAnswer))
    }

    // A 429, or a 403 that says rate limit in any case, is a rate limit. A bare 403, as an
    // organisation's SAML enforcement gives, is a bad answer.
    @Test func aRateLimitIsNamedAndABare403IsNot() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let gh = try FakeGH(in: folder)
        let repo = try #require(demoRepo)
        let host = cli(gh)
        let call = pinned + ["\(api)/releases/latest"]
        let cases: [(String, ReleaseRefusal)] = [
            ("gh: API rate limit exceeded for user (HTTP 403)\n", .rateLimited),
            ("gh: You have exceeded a Secondary Rate Limit (HTTP 403)\n", .rateLimited),
            ("gh: Too Many Requests (HTTP 429)\n", .rateLimited),
            ("gh: Resource protected by organization SAML enforcement (HTTP 403)\n", .badAnswer),
        ]
        for (err, refusal) in cases {
            try gh.answer(call, err: err, code: 1)
            await expectEqual(host.latestRelease(repo), .failure(refusal))
        }
    }

    // 1C M6: through gh a download is held to fileTimeout rather than requestTimeout. One slower
    // than a cut-short requestTimeout still arrives, and one that hangs past a cut-short
    // fileTimeout is offline.
    @Test func aFileReadGetsTheLongerLimit() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let gh = try FakeGH(in: folder)
        let repo = try #require(demoRepo)
        let bytes = Data("export default {}\n".utf8)
        let download =
            pinned + ["-H", "Accept:application/octet-stream", "\(api)/releases/assets/12"]
        var limits = InstallLimits.standard
        limits.requestTimeout = .milliseconds(500)
        try gh.answer(download, out: bytes, delay: 1)
        let slow = await cli(gh, limits: limits).download(asset(bytes), in: repo, limit: 100)
        expectEqual(slow, .success(bytes))
        limits = .standard
        limits.fileTimeout = .milliseconds(500)
        try gh.answer(download, sleeps: true)
        let hung = await cli(gh, limits: limits).download(asset(bytes), in: repo, limit: 100)
        expectEqual(hung, .failure(.offline))
    }

    // A JSON read is held to requestTimeout, whatever fileTimeout is: one slower than a cut-short
    // fileTimeout still arrives, and one that hangs past a cut-short requestTimeout is offline.
    @Test func aJSONReadKeepsTheShortOne() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let gh = try FakeGH(in: folder)
        let repo = try #require(demoRepo)
        var limits = InstallLimits.standard
        limits.fileTimeout = .milliseconds(500)
        try gh.answer(pinned + [api], out: Data(#"{"id":1296269}"#.utf8), delay: 1)
        await expectEqual(cli(gh, limits: limits).repoID(repo), .success(1_296_269))
        limits = .standard
        limits.requestTimeout = .milliseconds(500)
        try gh.answer(pinned + [api], sleeps: true)
        await expectEqual(cli(gh, limits: limits).repoID(repo), .failure(.offline))
    }

    // A download that is over its limit is too large, as it is over HTTPS.
    @Test func aDownloadOverItsLimitIsTooLarge() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let gh = try FakeGH(in: folder)
        let repo = try #require(demoRepo)
        let bytes = Data("export default {}\n".utf8)
        let download =
            pinned + ["-H", "Accept:application/octet-stream", "\(api)/releases/assets/12"]
        try gh.answer(download, out: bytes)
        let result = await cli(gh).download(asset(bytes), in: repo, limit: bytes.count - 1)
        expectEqual(result, .failure(.tooLarge))
    }

    @Test func theLoginReadsAuthStatus() async throws {
        let folder = try TemporaryFolder()
        defer { folder.remove() }
        let gh = try FakeGH(in: folder)
        let status = ["auth", "status", "--hostname", "github.com"]
        try gh.answer(status, code: 0)
        await expectEqual(cli(gh).login(), .signedIn)
        try gh.answer(status, err: "You are not logged into any GitHub hosts.\n", code: 1)
        await expectEqual(cli(gh).login(), .signedOut)
        let absent = gh.command(at: folder.appending("no-gh"))
        await expectEqual(GitHubCLI(gh: { absent }, limits: .standard).login(), .missing)
        // Before the app has found gh at all.
        await expectEqual(GitHubCLI(gh: { nil }, limits: .standard).login(), .missing)
    }
}
