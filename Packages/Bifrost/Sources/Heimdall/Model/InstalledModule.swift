import BifrostFoundation
import Foundation

// One installed version of a module, as installed.json keeps it: the version, and for a GitHub
// install the tag and the commit it pointed at, the SHA-256 of both files, the folder under
// Modules/installed/<id>/ that holds them, and when it went in, in milliseconds since 1970. A
// folder install has no tag or commit. The decode takes a missing or null tag and commit, and
// the encode writes null rather than leaving the key out, so the record always shows its shape.
package struct InstalledVersion: Codable, Sendable, Equatable {
    package var version: ModuleVersion
    package var tag: String?
    package var commit: String?
    package var manifestSha256: String
    package var codeSha256: String
    package var folder: String
    package var installedAt: Int

    private enum CodingKeys: String, CodingKey {
        case version, tag, commit, manifestSha256, codeSha256, folder, installedAt
    }

    package init(
        version: ModuleVersion, tag: String?, commit: String?, manifestSha256: String,
        codeSha256: String, folder: String, installedAt: Int
    ) {
        self.version = version
        self.tag = tag
        self.commit = commit
        self.manifestSha256 = manifestSha256
        self.codeSha256 = codeSha256
        self.folder = folder
        self.installedAt = installedAt
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(tag, forKey: .tag)
        try container.encode(commit, forKey: .commit)
        try container.encode(manifestSha256, forKey: .manifestSha256)
        try container.encode(codeSha256, forKey: .codeSha256)
        try container.encode(folder, forKey: .folder)
        try container.encode(installedAt, forKey: .installedAt)
    }
}

// An installed module as installed.json keeps it: the current version's manifest, where it came
// from, the version it runs and the one before it, which Go back returns to, and the tags the
// user has approved with the commit each pointed at, so a tag that moves later is caught. A
// GitHub install also keeps the repo's numeric id, which stays with the repo through a rename or
// a move, so another repo that takes its name later is caught too. A module installed before
// Bifrost kept the id has none until its next check reads it.
package struct InstalledModule: Codable, Sendable, Equatable {
    package var id: String
    package var manifest: ModuleManifest
    package var source: InstallSource
    package var repoID: Int?
    package var current: InstalledVersion
    package var previous: InstalledVersion?
    package var tags: [String: String]

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case id, manifest, source, repoID, current, previous, tags
    }

    // The fields of an entry of installed.json that this Bifrost knows.
    static let fields = Set(CodingKeys.allCases.map(\.stringValue))

    package init(
        id: String, manifest: ModuleManifest, source: InstallSource, repoID: Int?,
        current: InstalledVersion, previous: InstalledVersion?, tags: [String: String]
    ) {
        self.id = id
        self.manifest = manifest
        self.source = source
        self.repoID = repoID
        self.current = current
        self.previous = previous
        self.tags = tags
    }

    // A previous version that doesn't decode reads as none, as it only costs the module its way
    // back, and the store logs it. A record from before the repo id has no repoID key at all.
    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        manifest = try container.decode(ModuleManifest.self, forKey: .manifest)
        source = try container.decode(InstallSource.self, forKey: .source)
        repoID = try container.decodeIfPresent(Int.self, forKey: .repoID)
        current = try container.decode(InstalledVersion.self, forKey: .current)
        previous =
            try container.decodeIfPresent(Lenient<InstalledVersion>.self, forKey: .previous)?
            .decoded
        tags = try container.decode([String: String].self, forKey: .tags)
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(manifest, forKey: .manifest)
        try container.encode(source, forKey: .source)
        try container.encode(repoID, forKey: .repoID)
        try container.encode(current, forKey: .current)
        try container.encode(previous, forKey: .previous)
        try container.encode(tags, forKey: .tags)
    }

    // The module as the hub and Heimdall's core run it, from its current version's folder in the
    // support folder, with both hashes so every start checks the files again.
    package func entry(support: URL) -> ModuleEntry {
        ModuleEntry(
            manifest: manifest,
            folder: InstallFolders.path(id: id, folder: current.folder, in: support),
            codeSha256: current.codeSha256, manifestSha256: current.manifestSha256,
            origin: .installed(source))
    }

    // The version Go back returns to: the one before, but only while it's older than the current
    // one. Once the module has gone back, the version before is the newer one it left, and moving
    // to that is an update, which reads the source and checks the tag again first.
    package var olderVersion: InstalledVersion? {
        guard let previous, previous.version < current.version else { return nil }
        return previous
    }
}
