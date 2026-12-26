import BifrostFoundation
import BifrostTestSupport
import Testing

// The rules for paths and for the texts of a git folder (GitText.swift).

// MARK: - Paths

@Suite("paths")
struct PathEdgeTests {
    private let base = "/tmp/work"

    @Test(
        "a path resolves to an absolute normal form",
        arguments: [
            ("/a/b", "/a/b"), ("/a//b", "/a/b"), ("/a/./b", "/a/b"), ("/a/b/..", "/a"),
            ("/a/b/../../..", "/"), ("/a/b/", "/a/b"), ("/", "/"), ("a", "/tmp/work/a"),
            ("a/../b", "/tmp/work/b"), ("..", "/tmp"), (".", "/tmp/work"), ("", "/tmp/work"),
            ("/a b/é", "/a b/é"),
        ])
    func resolve(path: String, expected: String) {
        expectEqual(resolvePath(path, from: base), expected)
    }

    @Test(
        "a path is inside a root when it is below the root and not the root itself",
        arguments: [
            ("/a", "/a/b", true), ("/a", "/a/b/c", true), ("/a/", "/a/b", true),
            ("/a", "/a", false), ("/a", "/a/", false), ("/a", "/a/b/..", false),
            ("/a", "/ab", false), ("/a/b", "/a", false), ("/a", "/b", false),
            ("/a", "/a/../b", false), ("/a", "/a/b/../c", true), ("/", "/a", true),
            ("a", "a/b", true), ("a", "/tmp/work/a/b", true), ("/a", "a", false),
            ("/tmp/work", "x", true),
        ])
    func inside(root: String, path: String, expected: Bool) {
        expectEqual(isInside(root: root, path: path, base: base), expected)
    }
}

// MARK: - HEAD files and .git files

@Suite("a HEAD file")
struct HeadFileEdgeTests {
    private static let hash40 = String(repeating: "c", count: 40)
    private static let hash64 = String(repeating: "d", count: 64)

    @Test(
        "a branch ref gives its name",
        arguments: [
            ("ref: refs/heads/main\n", "main"), ("ref: refs/heads/main", "main"),
            (" ref: refs/heads/main \n", "main"), ("\nref: refs/heads/main\n", "main"),
            ("ref: refs/heads/main\r\n", "main"), ("ref: refs/heads/feat/a\n", "feat/a"),
            ("ref: refs/heads/v1", "v1"),
            // The trim is for the whole text. A space after the prefix is part of the name.
            ("ref: refs/heads/ spaced \n", " spaced"),
        ])
    func branch(text: String, expected: String) {
        expectEqual(branchOfHead(text), expected)
    }

    @Test(
        "a full hash gives HEAD",
        arguments: [
            hash40, hash40 + "\n", " " + hash40, hash40.uppercased() + "\r\n", hash64,
            hash64 + "\n",
            hash64.uppercased(),
        ])
    func detached(text: String) {
        expectEqual(branchOfHead(text), "HEAD")
    }

    @Test(
        "other text gives nothing and git decides",
        arguments: [
            "", " ", "\n", "  \n", "junk", "ref: refs/remotes/origin/x", "ref: refs/remotes/y\n",
            "ref: refs/heads/", "ref: refs/heads/\n", "ref: refs/heads/a\nb",
            // The HEAD file of a repository with reftable storage.
            "ref: refs/heads/.invalid\n",
            "ref: refs/heads/x\u{2028}y",
            "ref:refs/heads/main", "refs/heads/main",
            // A hash that is too short, too long or not hex.
            String(repeating: "c", count: 39), String(repeating: "c", count: 41),
            String(repeating: "c", count: 63), String(repeating: "c", count: 65),
            String(repeating: "g", count: 40),
        ])
    func other(text: String) {
        #expect(branchOfHead(text) == nil)
    }
}

@Suite("a .git file")
struct GitdirFileEdgeTests {
    @Test(
        "the path is the rest of the first gitdir line, trimmed",
        arguments: [
            ("gitdir: /abs/x\n", "/abs/x"), ("gitdir: /abs/x", "/abs/x"),
            ("gitdir:/abs/x", "/abs/x"), ("gitdir:\t/abs/x\t\n", "/abs/x"),
            ("gitdir:   ../r/.git/worktrees/w\r\n", "../r/.git/worktrees/w"),
            ("gitdir: /abs/x\ngitdir: /other\n", "/abs/x"),
            ("junk\ngitdir: /abs/x\n", "/abs/x"),
            ("gitdir: /a b/c  \n", "/a b/c"),
            // Each newline character ends a line: CR, NEL, U+2028 and U+2029.
            ("junk\rgitdir: /abs/x", "/abs/x"),
            ("gitdir: /abs/x\u{2028}gitdir: /o", "/abs/x"),
            ("gitdir: /abs/x\u{2029}gitdir: /o", "/abs/x"),
            ("gitdir: /abs/x\u{85}gitdir: /o", "/abs/x"),
            ("junk\u{2028}gitdir: /abs/x\u{85}", "/abs/x"),
        ])
    func path(text: String, expected: String) {
        expectEqual(gitdirOf(text), expected)
    }

    @Test(
        "a file with no path on its gitdir line gives nothing and git decides",
        arguments: [
            "", "\n", "junk", "x gitdir: /no", " gitdir: /no", "GITDIR: /no", "gitdir", "gitdir:",
            "gitdir:\n", "gitdir:   \n", "gitdir: \t \r\n", "gitdir:\n/next", "gitdir:\r\n/next",
            "gitdir: \n gitdir: /later",
            "gitdir:\r/next", "gitdir:\u{2028}/next", "gitdir:\u{2029}/next", "gitdir:\u{85}/next",
        ])
    func none(text: String) {
        #expect(gitdirOf(text) == nil)
    }
}

// MARK: - Branches

@Suite("branch from HEAD text")
struct BranchOfHeadTests {
    @Test("a branch, a detached head and other text are read")
    func reads() {
        expectEqual(branchOfHead("ref: refs/heads/feat/a\n"), "feat/a")
        expectEqual(branchOfHead(String(repeating: "a", count: 40) + "\n"), "HEAD")
        expectEqual(branchOfHead(String(repeating: "B", count: 64) + "\n"), "HEAD")
        #expect(branchOfHead("ref: refs/remotes/origin/x") == nil)
        #expect(branchOfHead("") == nil)
    }
}
