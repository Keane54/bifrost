// What the sandbox refused in one turn, from Claude Code's record of the session
// (docs/behaviour/reviews.md, "Checks that couldn't run").
import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews

@Suite("the record of what a round was refused")
struct RoundRecordTests {
    static let home = "/Users/me"
    static let marker = "input-abc.json"
    static let access = RoundAccess(
        folders: ["/Users/me/.nvm"],
        closedTools: [
            ClosedTool(name: "npm", folder: "/Users/me/tools"),
            ClosedTool(name: "node", folder: "/Users/me/tools", hasOtherCopy: true),
        ])

    static func line(_ output: String, type: String = "tool_result") -> String {
        let value: JSONValue = [
            "type": "user",
            "message": ["content": [["type": .string(type), "content": .string(output)]]],
        ]
        let data = (try? JSONEncoder().encode(value)) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    static func read(_ output: String) -> RoundRecord? {
        RoundRecord(
            "{\"type\":\"user\",\"message\":{\"content\":\"/skill bifrost-input=/x/\(marker)\"}}\n"
                + line(output) + "\n",
            marker: marker, access: access, home: home, exists: { $0.contains("/there/") })
    }

    // The ways that real commands say it, each with the folder to name.
    @Test(arguments: [
        ("ls: /Users/me/.foo: Operation not permitted", "/Users/me/.foo"),
        ("Error: EPERM: operation not permitted, open '/Users/me/.foo/a/b.json'", "/Users/me/.foo"),
        (
            "PermissionError: [Errno 1] Operation not permitted: '/Users/me/work/x/c.txt'",
            "/Users/me/work/x"
        ),
        (
            "cat: /Users/me/Library/Application Support/Foo/a: Operation not permitted",
            "/Users/me/Library/Application Support/Foo"
        ),
        ("bash: /Users/me/bin/tool: Operation not permitted", "/Users/me/bin"),
    ])
    func aClosedFolder(output: String, path: String) {
        expectEqual(Self.read(output)?.places, [RefusedPlace(path, .closed)])
    }

    // Node says that a module it can't read is missing, so a path that is on the disk counts too.
    @Test(arguments: [
        "Error: Cannot find module '/Users/me/there/sdk/a.js'",
        "cat: /Users/me/there/sdk/a.js: No such file or directory",
    ])
    func aClosedFileThatIsCalledMissing(output: String) {
        expectEqual(Self.read(output)?.places, [RefusedPlace("/Users/me/there/sdk", .closed)])
        let gone = output.replacing("/there/", with: "/gone/")
        expectEqual(Self.read(gone), RoundRecord())
    }

    // A cache and a folder that's open for reading say that a write was refused, so opening the
    // folder wouldn't help, and a place with logins stays closed anyway.
    @Test func aPlaceThatCannotBeOpened() {
        let cache = "open /Users/me/Library/Caches/go-build/1e/a-d: operation not permitted"
        expectEqual(Self.read(cache)?.places.first?.kind, .written)
        // mise says this at each start.
        let state = "failed to ln -sf /Users/me/.local/state/mise/a: Operation not permitted"
        expectEqual(Self.read(state)?.places, [RefusedPlace("/Users/me/.local/state", .written)])
        expectEqual(
            Self.read("touch: /Users/me/.nvm/x: Operation not permitted")?.places,
            [RefusedPlace("/Users/me/.nvm", .written)])
        expectEqual(
            Self.read("EPERM: operation not permitted, open '/Users/me/.npmrc'")?.places,
            [RefusedPlace("/Users/me/.npmrc", .secret)])
    }

    // A path that failed for another reason, the home itself, a path outside it and Bifrost's own
    // folders say nothing.
    @Test(arguments: [
        "cat: /Users/me/.foo: No such file or directory", "ls: /Users/me: Operation not permitted",
        "ps: /bin/ps: Operation not permitted", "touch: /Users/me/.bifrost/a: not permitted",
        "ls: /Users/me/.claude/projects: Operation not permitted",
    ])
    func nothingToName(output: String) {
        expectEqual(Self.read(output), RoundRecord())
    }

    // A closed tool counts when a command tried it.
    @Test(arguments: [
        "zsh: command not found: npm", "zsh: operation not permitted: /opt/homebrew/bin/npm",
        "env: npm: No such file or directory",
        "Permission to use Bash with command npm test has been denied.",
    ])
    func aClosedToolThatWasTried(output: String) {
        expectEqual(Self.read(output)?.tools, ["npm"])
        expectEqual(Self.read("npm warn: fine")?.tools, [])
    }

    // Another copy of a closed tool seems to have run when a runner prints its command and nothing
    // refuses it. A word in passing says nothing.
    @Test func anotherCopyThatRan() {
        expectEqual(Self.read("> made-up@1.0.0 test\n> node test.js\nok")?.others, ["node"])
        expectEqual(Self.read("node test.js\nok")?.others, ["node"])
        expectEqual(Self.read("npm test\nok")?.others, [])
        expectEqual(Self.read("node_modules\nthe node is fine")?.others, [])
    }

    // Only what came after the prompt of this round counts, and only what a command printed: the
    // session's own words are the claim that the record is there to check.
    @Test func onlyTheOutputOfThisTurn() {
        let refused = "ls: /Users/me/.foo: Operation not permitted"
        let prompt = "{\"type\":\"user\",\"message\":{\"content\":\"\(Self.marker)\"}}"
        let before = Self.line(refused) + "\n" + prompt + "\n"
        func record(_ text: String) -> RoundRecord? {
            RoundRecord(
                text, marker: Self.marker, access: Self.access, home: Self.home,
                exists: { _ in true })
        }
        expectEqual(record(before), RoundRecord())
        expectEqual(record(prompt + "\n" + Self.line(refused, type: "text")), RoundRecord())
        #expect(record(Self.line(refused)) == nil)
    }
}
