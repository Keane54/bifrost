import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// The one kind of module the hub and Heimdall's core run, whether it was loaded in Developer mode
// or installed, and an installed module's source as installed.json keeps it.

private let demo = ModuleManifest(
    id: "demo", name: "Demo", framework: 1, panels: [ModulePanel(id: "main", title: "Demo")])

@Suite("Module entry")
struct ModuleEntryTests {
    // A dev module shows its folder, and an installed one shows where it came from rather than
    // its copy in the support folder.
    @Test func anEntryShowsItsSource() throws {
        let dev = DevModule(manifest: demo, folder: "/Users/test/code/demo", sha256: "c0de").entry
        expectEqual(dev.source, "/Users/test/code/demo")
        #expect(dev.id == "demo" && dev.isDev)
        #expect(dev.codeSha256 == "c0de" && dev.manifestSha256 == nil)

        let copy = "/support/Modules/installed/demo/0123456789abcdef"
        let fromFolder = ModuleEntry(
            manifest: demo, folder: copy, codeSha256: "c0de", manifestSha256: "da7a",
            origin: .installed(.folder(path: "/Users/test/code/demo")))
        expectEqual(fromFolder.source, "/Users/test/code/demo")
        #expect(fromFolder.id == "demo" && !fromFolder.isDev)
        expectEqual(fromFolder.folder, copy)

        let repo = try #require(GitHubRepo.parse("example-owner/demo-module"))
        let fromGitHub = ModuleEntry(
            manifest: demo, folder: copy, codeSha256: "c0de", manifestSha256: "da7a",
            origin: .installed(.github(repo)))
        expectEqual(fromGitHub.source, "github.com/example-owner/demo-module")
        #expect(!fromGitHub.isDev)
    }

    // Each source keeps its kind beside its path or repo, and reading one back takes only what
    // Bifrost would have written.
    @Test func anInstallSourceRoundTrips() throws {
        let repo = try #require(GitHubRepo.parse("example-owner/demo-module"))
        let rows: [(InstallSource, [String: String])] = [
            (
                .folder(path: "/Users/test/code/demo"),
                ["kind": "folder", "path": "/Users/test/code/demo"]
            ),
            (.github(repo), ["kind": "github", "repo": "example-owner/demo-module"]),
        ]
        for (source, fields) in rows {
            let data = try JSONEncoder().encode(source)
            try expectEqual(JSONDecoder().decode([String: String].self, from: data), fields)
            try expectEqual(JSONDecoder().decode(InstallSource.self, from: data), source)
        }
        let bad = [
            #"{"kind":"folder","path":"code/demo"}"#, #"{"kind":"folder"}"#,
            #"{"kind":"folder","path":"/Users/test/code\u0000/demo"}"#,
            #"{"kind":"github","repo":"example-owner/.."}"#,
            #"{"kind":"elsewhere","repo":"example-owner/demo-module"}"#,
            #"{"path":"/Users/test/code/demo"}"#, "null",
        ]
        for json in bad {
            #expect(throws: DecodingError.self, "\(json)") {
                try JSONDecoder().decode(InstallSource.self, from: Data(json.utf8))
            }
        }
    }
}
