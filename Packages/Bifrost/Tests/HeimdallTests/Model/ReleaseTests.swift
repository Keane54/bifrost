import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// GitHub's answers for a release and a tag, as Bifrost reads them before it downloads anything.

private let manifestHash = String(repeating: "0123456789abcdef", count: 4)
private let codeHash = String(repeating: "fedcba9876543210", count: 4)
private let commit = String(repeating: "0123456789", count: 4)

private func quoted(_ text: String) -> String { "\"\(text)\"" }

private func digest(_ hex: String) -> String { quoted("sha256:" + hex) }

// An asset as GitHub lists it, with the keys Bifrost doesn't read as well. The digest is JSON, so
// it can be null, or left out with nil.
private func asset(_ id: Int, _ name: String, size: Int, digest: String?) -> String {
    var pairs = [
        #""id":\#(id)"#, #""name":\#(quoted(name))"#, #""size":\#(size)"#,
        #""content_type":"application/octet-stream""#, #""download_count":3"#,
    ]
    if let digest { pairs.append(#""digest":\#(digest)"#) }
    return "{" + pairs.joined(separator: ",") + "}"
}

private let manifestAsset = asset(
    11, "bifrost-module.json", size: 420, digest: digest(manifestHash))
private let codeAsset = asset(12, "module.js", size: 9_000, digest: digest(codeHash))
private let readme = asset(13, "README.md", size: 50, digest: "null")
private let archive = asset(14, "source.zip", size: 90_000, digest: quoted("sha512:abc"))

// A release answer, with the keys Bifrost doesn't read as well. The tag and the body are JSON,
// so either can be any value, or left out with nil.
private func release(
    tag: String? = quoted("v1.2.0"), body: String? = quoted(#"Fixes the list.\nAdds a panel."#),
    assets: [String] = [readme, manifestAsset, archive, codeAsset]
) -> String {
    var pairs = [
        #""url":"https://api.github.com/repos/owner/name/releases/1""#, #""draft":false"#,
        #""assets":[\#(assets.joined(separator: ","))]"#,
    ]
    if let tag { pairs.append(#""tag_name":\#(tag)"#) }
    if let body { pairs.append(#""body":\#(body)"#) }
    return "{" + pairs.joined(separator: ",") + "}"
}

private func parse(
    _ json: String, limits: InstallLimits = .standard
) -> Result<ReleaseInfo, ReleaseRefusal> {
    ReleaseInfo.parse(Data(json.utf8), limits: limits)
}

// The notes Bifrost keeps from a release whose body is this text.
private func notes(_ body: String) throws -> String {
    let encoded = String(decoding: try JSONEncoder().encode(body), as: UTF8.self)
    return try parse(release(body: encoded)).get().notes
}

// A release answer whose arrays and objects nest this deep, the answer itself included.
private func nested(_ depth: Int) -> String {
    let extra = String(repeating: "[", count: depth - 1) + String(repeating: "]", count: depth - 1)
    return "{" + #""extra":\#(extra),"# + String(release().dropFirst())
}

@Suite("Release")
struct ReleaseTests {
    // Only the two named files are read from the four assets, each with its id, size and
    // checksum, and the notes keep their line breaks.
    @Test func aReleaseParses() throws {
        let expected = ReleaseInfo(
            tag: "v1.2.0", version: try #require(ModuleVersion.parse("1.2.0")),
            notes: "Fixes the list.\nAdds a panel.",
            manifest: ReleaseAsset(
                id: 11, name: "bifrost-module.json", size: 420, sha256: manifestHash),
            code: ReleaseAsset(id: 12, name: "module.js", size: 9_000, sha256: codeHash))
        expectEqual(parse(release()), .success(expected))
        // A tag can leave out the v, a release with no notes has a null or missing body, and
        // GitHub's checksum comes back in lower case whatever case it came in.
        let plain = try parse(release(tag: quoted("1.2.0-rc.1"), body: "null")).get()
        expectEqual(plain.tag, "1.2.0-rc.1")
        expectEqual(plain.version, ModuleVersion.parse("1.2.0-rc.1"))
        expectEqual(plain.notes, "")
        try expectEqual(parse(release(body: nil)).get().notes, "")
        let upper = asset(12, "module.js", size: 9_000, digest: digest(codeHash.uppercased()))
        let lowered = try parse(release(assets: [manifestAsset, upper])).get()
        expectEqual(lowered.code.sha256, codeHash)
        // Files of exactly the caps pass, and so does an answer that nests 16 deep.
        let fullManifest = asset(
            11, "bifrost-module.json", size: 1_048_576, digest: digest(manifestHash))
        let fullCode = asset(12, "module.js", size: 4 * 1_048_576, digest: digest(codeHash))
        #expect((try? parse(release(assets: [fullManifest, fullCode])).get()) != nil)
        #expect((try? parse(nested(16)).get()) != nil)
    }

    @Test func eachBadReleaseIsRefused() {
        let noDigest = asset(12, "module.js", size: 9_000, digest: nil)
        let nullDigest = asset(11, "bifrost-module.json", size: 420, digest: "null")
        let sha512 = asset(
            12, "module.js", size: 9_000, digest: quoted("sha512:" + manifestHash + codeHash))
        let short = asset(12, "module.js", size: 9_000, digest: digest(String(codeHash.dropLast())))
        let longCode = asset(12, "module.js", size: 4 * 1_048_576 + 1, digest: digest(codeHash))
        let longManifest = asset(
            11, "bifrost-module.json", size: 1_048_577, digest: digest(manifestHash))
        let textID = #"{"id":"12","name":"module.js","size":9000,"digest":\#(digest(codeHash))}"#
        let hostileTag = #""rel\#u{202E}ase-"# + String(repeating: "x", count: 60) + "\""
        var smallAnswers = InstallLimits.standard
        smallAnswers.releaseBytes = 100
        let rows: [(String, String, InstallLimits, ReleaseRefusal)] = [
            ("no manifest", release(assets: [readme, codeAsset]), .standard, .missingFiles),
            ("no code", release(assets: [manifestAsset, archive]), .standard, .missingFiles),
            ("no assets at all", release(assets: []), .standard, .missingFiles),
            (
                "a null digest", release(assets: [nullDigest, codeAsset]), .standard,
                .noChecksums
            ),
            ("no digest", release(assets: [manifestAsset, noDigest]), .standard, .noChecksums),
            ("a sha512 digest", release(assets: [manifestAsset, sha512]), .standard, .noChecksums),
            ("63 hex", release(assets: [manifestAsset, short]), .standard, .noChecksums),
            ("code over 4 MiB", release(assets: [manifestAsset, longCode]), .standard, .tooLarge),
            (
                "manifest over 1 MiB", release(assets: [longManifest, codeAsset]), .standard,
                .tooLarge
            ),
            (
                "tag release-1", release(tag: quoted("release-1")), .standard,
                .tagNotAVersion("release-1")
            ),
            // R8: the tag is made printable and cut to 40 scalars before the text shows it.
            (
                "a hostile tag", release(tag: hostileTag), .standard,
                .tagNotAVersion("rel?ase-" + String(repeating: "x", count: 32))
            ),
            ("nesting of 17", nested(17), .standard, .badAnswer),
            ("not an object", "[1]", .standard, .badAnswer),
            ("not JSON", "{", .standard, .badAnswer),
            ("no tag_name", release(tag: nil), .standard, .badAnswer),
            ("tag_name as a number", release(tag: "1"), .standard, .badAnswer),
            ("body as a number", release(body: "1"), .standard, .badAnswer),
            ("an answer over its cap", release(), smallAnswers, .badAnswer),
            (
                "our file with a text id", release(assets: [manifestAsset, textID]), .standard,
                .badAnswer
            ),
            (
                "two files named module.js", release(assets: [manifestAsset, codeAsset, codeAsset]),
                .standard, .badAnswer
            ),
            // The checks go in order: the answer's shape, the tag, the files, then their
            // checksums and sizes.
            (
                "a bad tag and a missing file", release(tag: quoted("main"), assets: [codeAsset]),
                .standard, .tagNotAVersion("main")
            ),
            (
                "a missing file and no checksum", release(assets: [noDigest]), .standard,
                .missingFiles
            ),
            (
                "no checksum and too large", release(assets: [longManifest, noDigest]), .standard,
                .noChecksums
            ),
        ]
        for (label, json, limits, refusal) in rows {
            expectEqual(parse(json, limits: limits), .failure(refusal), "\(label)")
        }
        // Without its assets key the answer isn't one of GitHub's.
        let noAssets = #"{"tag_name":"v1.2.0","body":null}"#
        expectEqual(parse(noAssets), .failure(.badAnswer))
    }

    // The notes lose anything that could hide text or turn it round, keep tabs and line breaks,
    // and are cut to 4,000 UTF-16 units between whole characters.
    @Test func notesAreCleanedAndCut() throws {
        try expectEqual(notes("a\u{202E}b\u{200B}c\nd\te\r\nf"), "abc\nd\te\nf")
        let long = try notes(String(repeating: "a", count: 10_000))
        expectEqual(long, String(repeating: "a", count: 4_000))
        // A family emoji is 11 units, four people joined by three ZWJs. Straddling the cut it
        // goes whole, and ending right on it, it stays whole.
        let family = "\u{1F469}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}"
        expectEqual(family.utf16.count, 11)
        let straddling = String(repeating: "a", count: 3_995) + family + "bbbb"
        try expectEqual(notes(straddling), String(repeating: "a", count: 3_995))
        let ending = String(repeating: "a", count: 3_989) + family + "bbbb"
        let kept = try notes(ending)
        expectEqual(kept, String(repeating: "a", count: 3_989) + family)
        expectEqual(kept.utf16.count, 4_000)
    }

    @Test func aTagRefPeels() {
        func ref(type: String, sha: String) -> Data {
            Data(
                #"""
                {"ref":"refs/tags/v1.2.0","node_id":"REF_1","url":"https://api.github.com/x",
                "object":{"sha":"\#(sha)","type":"\#(type)","url":"https://api.github.com/y"}}
                """#.utf8)
        }
        expectEqual(TagTarget.parse(ref(type: "commit", sha: commit)), .commit(commit))
        expectEqual(TagTarget.parse(ref(type: "tag", sha: commit)), .tag(commit))
        expectEqual(TagTarget.parse(ref(type: "commit", sha: commit.uppercased())), .commit(commit))
        // An annotated tag's own sha sits beside its object, and only the object counts.
        let annotated = #"""
            {"tag":"v1.2.0","sha":"\#(String(repeating: "f", count: 40))","message":"Release",
            "object":{"sha":"\#(commit)","type":"commit"}}
            """#
        expectEqual(TagTarget.parse(Data(annotated.utf8)), .commit(commit))
        let object = #""object":{"sha":"\#(commit)","type":"commit"}"#
        let deep = "{" + #""x":"# + String(repeating: "[", count: 16)
            + String(repeating: "]", count: 16) + "," + object + "}"
        let refused: [(String, Data)] = [
            ("a short sha", ref(type: "commit", sha: String(commit.dropLast()))),
            ("a sha that isn't hex", ref(type: "commit", sha: String(commit.dropLast()) + "g")),
            ("a blob", ref(type: "blob", sha: commit)),
            ("a list of refs", Data(#"[{"object":{"sha":"\#(commit)","type":"commit"}}]"#.utf8)),
            ("no object", Data(#"{"ref":"refs/tags/v1.2.0"}"#.utf8)),
            ("nesting of 17", Data(deep.utf8)),
            ("not JSON", Data("{".utf8)),
        ]
        for (label, data) in refused {
            #expect(TagTarget.parse(data) == nil, "\(label)")
        }
    }

    // M4: only the id at the top of the repo's answer counts, never its owner's or a fork's
    // parent's, and it has to be a whole number above 0 within the release's caps.
    @Test func aRepoAnswerGivesItsID() {
        let limits = InstallLimits.standard
        let fork = #"""
            {"id":1296269,"full_name":"example-owner/demo-module","owner":{"id":42},
            "fork":true,"parent":{"id":7,"owner":{"id":8}},"id_like":"x"}
            """#
        expectEqual(RepoAnswer.id(Data(fork.utf8), limits: limits), 1_296_269)
        expectEqual(RepoAnswer.id(Data(#"{"id":5.0}"#.utf8), limits: limits), 5)
        var small = limits
        small.releaseBytes = fork.utf8.count - 1
        let deep = #"{"id":1,"x":"# + String(repeating: "[", count: 16)
            + String(repeating: "]", count: 16) + "}"
        let refused: [(String, Data, InstallLimits)] = [
            ("no id", Data(#"{"owner":{"id":42}}"#.utf8), limits),
            ("a null id", Data(#"{"id":null}"#.utf8), limits),
            ("an id in words", Data(#"{"id":"1296269"}"#.utf8), limits),
            ("a fraction", Data(#"{"id":1.5}"#.utf8), limits),
            ("zero", Data(#"{"id":0}"#.utf8), limits),
            ("below zero", Data(#"{"id":-3}"#.utf8), limits),
            ("past Int", Data(#"{"id":1e300}"#.utf8), limits),
            ("a list", Data(#"[{"id":1}]"#.utf8), limits),
            ("over the cap", Data(fork.utf8), small),
            ("nesting of 17", Data(deep.utf8), limits),
            ("not JSON", Data("{".utf8), limits),
        ]
        for (label, data, caps) in refused {
            #expect(RepoAnswer.id(data, limits: caps) == nil, "\(label)")
        }
    }

    @Test func eachRefusalHasItsText() {
        let rows: [(ReleaseRefusal, String)] = [
            (.notARepo, "That isn't a GitHub repository. Use owner/name or a github.com link."),
            (
                .notFoundSignIn,
                "Bifrost couldn't find that repository. If it's private, sign in to gh in "
                    + "Terminal and try again."
            ),
            (
                .notFoundWithGh,
                "Bifrost couldn't find that repository, and your gh login can't see it either."
            ),
            (.noRelease, "That repository has no releases yet."),
            (
                .missingFiles,
                "The latest release needs both bifrost-module.json and module.js attached."
            ),
            (
                .noChecksums,
                "GitHub has no checksums for the latest release's files, so Bifrost can't check "
                    + "them. Upload them to the release again."
            ),
            (
                .checksumMismatch,
                "A downloaded file doesn't match its checksum, so Bifrost didn't use it."
            ),
            (
                .tagNotAVersion("release-1"),
                "The latest release's tag, release-1, isn't a version like v1.2.0."
            ),
            (.tooLarge, "A file in the latest release is bigger than Bifrost allows."),
            (.rateLimited, "GitHub is limiting requests from this Mac, so try again later."),
            (.offline, "Bifrost couldn't reach GitHub. Check your connection and try again."),
            (.badAnswer, "GitHub sent an answer Bifrost couldn't read, so try again later."),
            (
                .repoChanged,
                "This repo isn't the one you installed from, as GitHub now gives it a different "
                    + "id, so Bifrost won't update from it."
            ),
        ]
        for (refusal, text) in rows {
            expectEqual(refusal.text, text, "\(refusal)")
        }
    }

    // The standard caps, where the two file caps are the ones Load keeps.
    @Test func theStandardCapsHoldTheirValues() {
        let limits = InstallLimits.standard
        expectEqual(limits.manifestBytes, ModuleFolder.manifestBytes)
        expectEqual(limits.manifestBytes, 1_048_576)
        expectEqual(limits.codeBytes, ModuleLimits.standard.codeBytes)
        expectEqual(limits.codeBytes, 4 * 1_048_576)
        expectEqual(limits.releaseBytes, 1_048_576)
        expectEqual(limits.tagRefBytes, 64 * 1_024)
        expectEqual(limits.nesting, 16)
        expectEqual(limits.notesUnits, 4_000)
        expectEqual(limits.requestTimeout, .seconds(30))
        expectEqual(limits.redirectHops, 3)
        expectEqual(limits.keptTags, 100)
        expectEqual(limits.firstCheck, .seconds(60))
        expectEqual(limits.checkEvery, .seconds(86_400))
        expectEqual(limits.sampleDataBytes, 1_048_576)
    }
}
