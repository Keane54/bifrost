// The name of a GitHub repository, which is also a part of the paths of its clone.
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostFoundation

private func repo(_ text: String) throws -> RepoName {
    try #require(RepoName(text))
}

@Suite("the name of a repository", .testTimeLimit)
struct RepoNameTests {
    @Test func aNameThatCouldLeaveTheFolderIsRefused() {
        let refused = [
            ".", "..", "a/b", "-x", "", String(repeating: "a", count: 101), "é", "a\u{0}b", "a b",
        ]
        for part in refused {
            #expect(RepoName(owner: part, name: "ok") == nil, "owner \(part.debugDescription)")
            #expect(RepoName(owner: "ok", name: part) == nil, "name \(part.debugDescription)")
        }
        #expect(RepoName("owner") == nil)
        #expect(RepoName("a/b/c") == nil)
        #expect(RepoName("a/") == nil)
        #expect(RepoName(owner: String(repeating: "a", count: 100), name: "a.b_c-d") != nil)
        #expect(RepoName(owner: "a-", name: "...") != nil)
    }

    @Test func namesSortByTheirKey() throws {
        #expect(try repo("B/x") > repo("a/z"))
    }

    // GitHub names have no case: two spellings are one repository, in a set and in a compare.
    @Test func twoSpellingsOfOneNameAreEqual() throws {
        let upper = try repo("Owner-A/Repo.B")
        let lower = try repo("owner-a/repo.b")
        expectEqual(upper, lower)
        expectEqual(Set([upper, lower]).count, 1)
        #expect(!(upper < lower) && !(lower < upper))
        expectEqual(upper.description, "Owner-A/Repo.B")
    }

    @Test func aRepoNameCodesAsOwnerSlashName() throws {
        let name = try #require(RepoName("Owner-A/Repo.B"))
        let data = try JSONEncoder().encode([name])
        expectEqual(String(decoding: data, as: UTF8.self), #"["Owner-A\/Repo.B"]"#)
        let decoded = try JSONDecoder().decode([RepoName].self, from: data)
        expectEqual(decoded.first?.description, "Owner-A/Repo.B")
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode([RepoName].self, from: Data(#"["a/b/c"]"#.utf8))
        }
    }
}
