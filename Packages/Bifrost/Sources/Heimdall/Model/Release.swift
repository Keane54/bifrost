import BifrostFoundation
import BifrostModuleHostCore
import Foundation

// One of a release's two files as GitHub lists it: the id a download asks for, the name, the size
// GitHub gives and the SHA-256 GitHub worked out when the file was uploaded, in lower-case hex.
// A download is held to both.
package struct ReleaseAsset: Sendable, Equatable {
    package let id: Int
    package let name: String
    package let size: Int
    package let sha256: String

    package init(id: Int, name: String, size: Int, sha256: String) {
        self.id = id
        self.name = name
        self.size = size
        self.sha256 = sha256
    }
}

// The latest release of a module's repo, read from GitHub's answer: the tag and the version it
// names, the notes cleaned and cut for the update approval, and the module's two files.
package struct ReleaseInfo: Sendable, Equatable {
    package let tag: String
    package let version: ModuleVersion
    package let notes: String
    package let manifest: ReleaseAsset
    package let code: ReleaseAsset

    // How much of a tag that isn't a version the refusal shows.
    private static let shownTag = 40
    private static let digestPrefix = "sha256:"

    package init(
        tag: String, version: ModuleVersion, notes: String, manifest: ReleaseAsset,
        code: ReleaseAsset
    ) {
        self.tag = tag
        self.version = version
        self.notes = notes
        self.manifest = manifest
        self.code = code
    }

    // Reads GitHub's answer for a release, or says what's wrong with it. The answer is untrusted,
    // so its size and nesting are checked on the raw bytes before anything decodes it. Only
    // tag_name, body and the two files in assets are read, and any other asset is skipped
    // whatever its shape. An answer that isn't shaped like GitHub's goes first, then a tag that
    // isn't a version, then a missing file, a missing checksum and a file that's too big.
    package static func parse(
        _ data: Data, limits: InstallLimits
    ) -> Result<ReleaseInfo, ReleaseRefusal> {
        guard data.count <= limits.releaseBytes,
            JSONNesting.isWithin(data, depth: limits.nesting),
            let value = try? JSONDecoder().decode(WireValue.self, from: data),
            case .object(let fields) = value, case .string(let tag)? = fields["tag_name"],
            let notes = notes(fields["body"], limit: limits.notesUnits),
            case .array(let assets)? = fields["assets"]
        else { return .failure(.badAnswer) }
        do throws(ReleaseRefusal) {
            let manifest = try listed(ModuleFolder.manifestName, in: assets)
            let code = try listed(ModuleFolder.codeName, in: assets)
            guard let version = ModuleVersion.fromTag(tag) else {
                throw .tagNotAVersion(ModuleManifest.printable(tag, limit: shownTag))
            }
            guard let manifest, let code else { throw .missingFiles }
            guard let manifestHash = sha256(manifest.digest), let codeHash = sha256(code.digest)
            else { throw .noChecksums }
            if manifest.size > limits.manifestBytes || code.size > limits.codeBytes {
                throw .tooLarge
            }
            return .success(
                ReleaseInfo(
                    tag: tag, version: version, notes: notes,
                    manifest: ReleaseAsset(
                        id: manifest.id, name: ModuleFolder.manifestName, size: manifest.size,
                        sha256: manifestHash),
                    code: ReleaseAsset(
                        id: code.id, name: ModuleFolder.codeName, size: code.size,
                        sha256: codeHash)))
        } catch {
            return .failure(error)
        }
    }

    // One of the module's files as the answer lists it, before its digest is checked.
    private struct Listed {
        let id: Int
        let size: Int
        let digest: WireValue?
    }

    // The asset with exactly this name, or nil when there's none. Ours needs a whole positive id
    // and a whole size, and GitHub never lists two files of one name in a release, so an answer
    // that does isn't one of GitHub's.
    private static func listed(_ name: String, in assets: [WireValue]) throws(ReleaseRefusal)
        -> Listed?
    {
        let matches = assets.compactMap { asset -> [String: WireValue]? in
            guard case .object(let fields) = asset, case .string(let given)? = fields["name"],
                given.utf8.elementsEqual(name.utf8)
            else { return nil }
            return fields
        }
        guard let fields = matches.first else { return nil }
        guard matches.count == 1, let id = whole(fields["id"]), id > 0,
            let size = whole(fields["size"]), size >= 0
        else { throw .badAnswer }
        return Listed(id: id, size: size, digest: fields["digest"])
    }

    // GitHub's digest of a file is "sha256:" and 64 hex characters, which come back in lower case
    // to match the hash of the downloaded bytes. A missing or null digest, another algorithm or a
    // short hash is no checksum Bifrost can use.
    private static func sha256(_ digest: WireValue?) -> String? {
        guard case .string(let text)? = digest, text.utf8.starts(with: digestPrefix.utf8) else {
            return nil
        }
        return lowerHex(text.utf8.dropFirst(digestPrefix.utf8.count), count: 64)
    }

    // The notes as the update approval shows them: with no character that could hide text or
    // turn it round, keeping tabs and line breaks, and cut between whole characters, so an emoji
    // at the cut goes whole or not at all. A release with no notes has a null body.
    private static func notes(_ body: WireValue?, limit: Int) -> String? {
        switch body {
        case nil, .null?: ""
        case .string(let text)?: FieldText.cut(cleanText(text, lines: true)[...], to: limit)
        default: nil
        }
    }

    // A whole number that fits an Int. Int(exactly:) gives nil for a fraction or a number past
    // Int's range, so no answer can trap it.
    private static func whole(_ value: WireValue?) -> Int? {
        guard case .number(let number)? = value else { return nil }
        return Int(exactly: number)
    }
}

// What a tag ref, or an annotated tag, points at: a commit, or another tag object to read in turn.
// GitHub's answers for both carry it as object, with its type and its 40-hex sha.
package enum TagTarget: Sendable, Equatable {
    case commit(String), tag(String)

    // Reads the object of GitHub's answer for a ref or a tag, or nil for anything else. The size
    // and nesting are checked on the raw bytes first, as for a release.
    package static func parse(_ data: Data) -> TagTarget? {
        let limits = InstallLimits.standard
        guard data.count <= limits.tagRefBytes, JSONNesting.isWithin(data, depth: limits.nesting),
            let value = try? JSONDecoder().decode(WireValue.self, from: data),
            case .object(let fields) = value, case .object(let object)? = fields["object"],
            case .string(let type)? = object["type"], case .string(let sha)? = object["sha"],
            let hex = lowerHex(sha.utf8[...], count: 40)
        else { return nil }
        switch type {
        case "commit": return .commit(hex)
        case "tag": return .tag(hex)
        default: return nil
        }
    }
}

// GitHub's answer for a repo, of which Bifrost reads only the numeric id at its top level. The id
// stays with the repo through a rename or a move to another owner, so a repo made later under the
// same name has another one.
package enum RepoAnswer {
    // The repo's id, a whole number above 0, or nil for anything else. The size and nesting are
    // checked on the raw bytes first, as for a release and under the same cap, as a fork's answer
    // carries the whole answers of its parent and its source inside it.
    package static func id(_ data: Data, limits: InstallLimits) -> Int? {
        guard data.count <= limits.releaseBytes,
            JSONNesting.isWithin(data, depth: limits.nesting),
            let value = try? JSONDecoder().decode(WireValue.self, from: data),
            case .object(let fields) = value, case .number(let number)? = fields["id"],
            let id = Int(exactly: number), id > 0
        else { return nil }
        return id
    }
}

// Exactly count hex characters of either case, in lower case, or nil. Each byte is checked first,
// so the text is plain ASCII by the time it's lowered.
private func lowerHex(_ bytes: Substring.UTF8View, count: Int) -> String? {
    guard bytes.count == count, bytes.allSatisfy(isHexByte) else { return nil }
    return String(decoding: bytes, as: UTF8.self).lowercased()
}

private func isHexByte(_ byte: UInt8) -> Bool {
    (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
        || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains(byte)
        || (UInt8(ascii: "A")...UInt8(ascii: "F")).contains(byte)
}
