import Foundation

// Where an installed module came from: a folder on this Mac, which Bifrost copied the two files
// out of, or a GitHub repo's releases. installed.json keeps it as {"kind": "folder", "path": …}
// or {"kind": "github", "repo": "owner/name"}, and the repo goes through GitHubRepo's checks as
// it decodes, so a hand-edited file can't point an update anywhere else.
package enum InstallSource: Codable, Sendable, Equatable {
    case folder(path: String)
    case github(GitHubRepo)

    private enum Kind: String, Codable {
        case folder, github
    }

    private enum CodingKeys: String, CodingKey {
        case kind, path, repo
    }

    // How Bifrost shows the source: the folder's path, or github.com/owner/name.
    package var shown: String {
        switch self {
        case .folder(let path): path
        case .github(let repo): repo.shown
        }
    }

    // Bifrost only ever saves the absolute path of the folder the user picked, so anything else,
    // or a path holding a NUL, which no real path can, isn't a source it wrote.
    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .kind) {
        case .folder:
            let path = try container.decode(String.self, forKey: .path)
            guard path.hasPrefix("/"), !path.utf8.contains(0) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .path, in: container, debugDescription: "Not an absolute path.")
            }
            self = .folder(path: path)
        case .github:
            self = .github(try container.decode(GitHubRepo.self, forKey: .repo))
        }
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .folder(let path):
            try container.encode(Kind.folder, forKey: .kind)
            try container.encode(path, forKey: .path)
        case .github(let repo):
            try container.encode(Kind.github, forKey: .kind)
            try container.encode(repo, forKey: .repo)
        }
    }
}

// How a module got onto Bifrost's list: loaded from a folder in Developer mode, or installed.
package enum ModuleOrigin: Sendable, Equatable {
    case dev
    case installed(InstallSource)
}

// One module Bifrost can run, whichever way it came, so the hub, Heimdall's core and Settings
// treat a dev module and an installed one alike. folder is where a start reads the files from,
// and every start checks module.js against codeSha256 again. An installed module's manifest has
// its hash too, as its files are a copy that should never change, while a dev module's manifest
// is read afresh at each Reload. The id, whether it's a dev module and the line that shows where
// it came from all follow from the manifest and origin, so they can't drift from them. sampleData
// is a dev module's Use sample data switch, which answers its calls from sample-data.json in its
// folder rather than from Bifrost's real services, and an installed module never has it on.
package struct ModuleEntry: Sendable, Equatable {
    package var manifest: ModuleManifest
    package var folder: String
    package var codeSha256: String
    package var manifestSha256: String?
    package var origin: ModuleOrigin
    package var sampleData: Bool

    package init(
        manifest: ModuleManifest, folder: String, codeSha256: String, manifestSha256: String?,
        origin: ModuleOrigin, sampleData: Bool = false
    ) {
        self.manifest = manifest
        self.folder = folder
        self.codeSha256 = codeSha256
        self.manifestSha256 = manifestSha256
        self.origin = origin
        self.sampleData = sampleData
    }

    package var id: String { manifest.id }

    package var isDev: Bool { origin == .dev }

    // Where the module came from, as an approval, a Discuss request and Settings show it: a dev
    // module's folder, a folder install's source folder or github.com/owner/name. An installed
    // module runs from its own copy in the support folder, which isn't worth showing.
    package var source: String {
        switch origin {
        case .dev: folder
        case .installed(let source): source.shown
        }
    }
}
