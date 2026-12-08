import Foundation
import Testing

@testable import Heimdall

// A GitHub repo, as the install dialog takes it and installed.json keeps it.

@Suite("GitHub repo")
struct GitHubRepoTests {
    @Test func eachRepoFormParses() throws {
        let forms = [
            "owner/name", "github.com/owner/name/", "https://github.com/owner/name.git",
            "  owner/name  ", "https://github.com/owner/name.git/",
        ]
        for form in forms {
            let repo = try #require(GitHubRepo.parse(form), "\(form)")
            #expect(repo.owner == "owner", "\(form)")
            #expect(repo.name == "name", "\(form)")
            #expect(repo.path == "owner/name", "\(form)")
            #expect(repo.shown == "github.com/owner/name", "\(form)")
            #expect(repo == GitHubRepo.parse("owner/name"), "\(form)")
        }
        // The longest owner and name pass, with every character each can hold.
        let owner = "Ab-" + String(repeating: "9", count: 36)
        let name = "N.a_m-e" + String(repeating: "x", count: 93)
        let longest = try #require(GitHubRepo.parse("\(owner)/\(name)"))
        #expect(longest.owner == owner)
        #expect(longest.name == name)
    }

    @Test func eachBadRepoIsRefused() {
        let rows = [
            "owner", "owner/name/extra", "https://example.com/owner/name",
            "http://github.com/owner/name", "owner/..", "owner/.", "-owner/name",
            String(repeating: "o", count: 40) + "/name", "owner/na me", "owner/name?tab=1",
            "git@github.com:owner/name", "owner/name\u{202E}", "", "/name", "owner/",
            "owner/" + String(repeating: "n", count: 101), "owner/name//", "own_er/name",
            "github.com/owner", "owner/.git", "owner/.git/", "owner/name/.git",
        ]
        for input in rows {
            #expect(GitHubRepo.parse(input) == nil, "\(input.debugDescription)")
        }
    }

    // installed.json keeps a repo as its owner/name path, and reading one back runs it through
    // parse, so a hand-edited file can't point a request at another path or host.
    @Test func aStoredRepoIsCheckedAsItDecodes() throws {
        let repo = try #require(GitHubRepo.parse("https://github.com/owner/name"))
        let data = try JSONEncoder().encode(repo)
        #expect(try JSONDecoder().decode(String.self, from: data) == "owner/name")
        #expect(try JSONDecoder().decode(GitHubRepo.self, from: data) == repo)
        let bad = [
            #""owner/../name""#, #""example.com/owner/name""#, #""owner/name\#u{202E}""#,
            #""owner/name?x=1""#, "1", "null",
        ]
        for json in bad {
            #expect(throws: DecodingError.self, "\(json)") {
                try JSONDecoder().decode(GitHubRepo.self, from: Data(json.utf8))
            }
        }
    }
}
