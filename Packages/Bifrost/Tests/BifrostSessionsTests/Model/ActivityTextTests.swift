import BifrostFoundation
import BifrostSessions
import BifrostTestSupport
import Testing

// The texts of a session's activity: no secret gets through, and what's no secret stays readable.
@Suite("activity texts")
struct ActivityTextTests {
    // Each command has the made-up secret s3cr3t-value-0815 in a place of its own.
    @Test(arguments: [
        "TOKEN=s3cr3t-value-0815 npm publish",
        "export NPM_TOKEN='s3cr3t-value-0815'",
        "DB_PASSWORD=\"s3cr3t-value-0815\" ./run",
        "MY_API_KEY=s3cr3t-value-0815 curl https://example.com",
        "tool login --password s3cr3t-value-0815",
        "tool login --password=s3cr3t-value-0815",
        "tool --api-key 's3cr3t-value-0815' list",
        "psql postgres://me:s3cr3t-value-0815@db.example.com/app",
        "curl -u me:s3cr3t-value-0815 https://example.com",
        "curl -H 'Authorization: Basic s3cr3t-value-0815' https://example.com",
        "curl -H \"X-Api-Key: s3cr3t-value-0815\" https://example.com",
        "curl -d '{\"password\": \"s3cr3t-value-0815\"}' https://example.com",
        "printf 'x'\nSECRET=s3cr3t-value-0815 ./next",
    ])
    func aSecretInACommandNeverShows(command: String) throws {
        let shown = try #require(ActivityText.command(command))
        #expect(!shown.contains("s3cr3t"), "\(shown)")
        #expect(shown.contains(TokenMask.replacement))
        #expect(!ActivityText.tool("Bash", command).text.contains("s3cr3t"))
    }

    // A form that TokenMask knows goes from ordinary words as well, and so does an assignment.
    @Test func aSecretInAnAnswerNeverShows() {
        let token = "ghp_" + String(repeating: "a1B2", count: 9)
        let answer = "I've set TOKEN=s3cr3t-value-0815 and used \(token)."
        for shown in [
            ActivityText.prose(answer, max: 500), ActivityText.ending(answer, max: 500),
            ActivityText.problem(answer, kind: nil),
        ] {
            #expect(shown?.contains("s3cr3t") == false && shown?.contains("a1B2") == false)
        }
    }

    @Test(arguments: [
        "npm run test -- --grep tokens", "git log --author me", "ls -la src/keys",
        "echo $TOKEN", "curl -H \"Authorization: Bearer $TOKEN\" https://example.com",
        "TOKEN=$OTHER ./run", "git commit -m 'Fix the monkey: it jumps'",
    ])
    func anOrdinaryCommandStaysAsItIs(command: String) {
        expectEqual(ActivityText.command(command), command)
    }

    @Test func aSentenceAboutATokenStaysAsItIs() {
        let text = "The token: it's in your settings. Which password should I use?"
        expectEqual(ActivityText.prose(text, max: 500), text)
    }

    @Test func aLongAnswerShowsItsEnd() throws {
        let start = String(repeating: "Something came before. ", count: 100)
        let shown = try #require(ActivityText.ending(start + "\n\nShall I go on?", max: 200))
        #expect(shown.hasSuffix("Shall I go on?") && shown.count <= 200)
        expectEqual(ActivityText.ending(" Done. ", max: 200), "Done.")
        #expect(ActivityText.ending("\n", max: 200) == nil)
    }

    @Test func aToolSaysWhatItDoes() {
        func text(_ name: String, _ argument: String? = nil) -> String {
            ActivityText.tool(name, argument).text
        }
        expectEqual(text("Bash", "npm test\nnpm run lint"), "npm test")
        expectEqual(text("Bash"), "running a command")
        expectEqual(text("Edit", "/work/app/Main.swift"), "editing Main.swift")
        expectEqual(text("mcp__tickets__find_all"), "using tickets find all")
        #expect(ActivityText.tool("Bash", "ls").isCommand)
        #expect(!ActivityText.tool("Read", "/a/b").isCommand)
    }
}
