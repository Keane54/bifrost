// The user's own statusline never runs in a session that Bifrost starts (docs/behaviour/actions.md,
// "Your statusline"). Each way of starting Claude Code is on the list of this suite.
import BifrostDailyUpdate
import BifrostFoundation
import BifrostReviews
import BifrostSessions
import BifrostTestSupport
import Foundation
import Heimdall
import Testing

private let id: SessionID = "f3a9c2d1-4b5e-4c6d-8e7f-0a1b2c3d4e5f"
private let folder = URL(filePath: "/nonexistent/io/7", directoryHint: .isDirectory)
private let skills = URL(filePath: "/nonexistent/bifrost-skills", directoryHint: .isDirectory)

@Suite("the statusline of the sessions that Bifrost starts")
struct StatuslineTests {
    // A print run draws no statusline, and disableAllHooks turns it off. Any other session needs
    // a command that does nothing and a refresh of its own: Claude Code merges the statusLine
    // field by field, so with no refresh it takes the one of the user.
    private static func hidesTheStatusline(_ arguments: [String]) -> Bool {
        if arguments.first == "-p" { return true }
        guard let flag = arguments.firstIndex(of: "--settings"), flag + 1 < arguments.count,
            let value = try? JSONDecoder().decode(
                JSONValue.self, from: Data(arguments[flag + 1].utf8)),
            let settings = value.object
        else { return false }
        if settings["disableAllHooks"] == true { return true }
        let line = settings["statusLine"]?.object
        return line?["command"] == "true" && line?["refreshInterval"] == 86400
    }

    private static func newSession(_ prompt: String, options: Bool) throws -> [String] {
        SessionCommandArgs.newSession(
            try NewSessionSpec.check(
                cwd: "/p", name: "bifrost-test-n", model: options ? .haiku : .standard,
                permissionMode: options ? .plan : nil, prompt: prompt, worktree: options
            ).get())
    }

    private static func ticketSettings() -> (DailySettings, MCPInventory) {
        let tools = ["mcp__board__get_item", "mcp__board__update_item"]
        var settings = DailySettings.defaults
        settings.source = DailySource(server: "board", tools: [tools[0]])
        settings.ticketEdits.tools = [.criteria: tools[1]]
        let board = MCPServer(name: "board", status: "connected", tools: tools)
        return (settings, MCPInventory(servers: [board], tools: tools))
    }

    // Every way of starting Claude Code but the resume of a session that Bifrost has.
    private static func starts() throws -> [String: [String]] {
        var parked = SessionRow.test(sessionId: id.text, kind: .external, state: .parked)
        parked.currentId = id.text
        let clone = "/nonexistent/reviews/repos/o/r"
        let sandbox = try #require(
            RequestSandbox.settings(
                SessionPaths(
                    clone: clone, worktree: clone + "/.bifrost-worktrees/7",
                    inputFolder: clone + "/.bifrost-io/7", reviews: "/nonexistent/reviews",
                    home: "/Users/someone")))
        // The comment, conflict and CI rounds differ only in their prompt.
        func round(_ prompt: String) -> [String] {
            PRSessionArgs.request(
                name: "r-7-request", model: .standard, inputFolder: folder, skills: skills,
                settings: sandbox, prompt: prompt)
        }
        let input = folder.appending(path: "input.json")
        let (settings, inventory) = ticketSettings()
        return [
            // Also a start by a module, and the new session of a Hand over.
            "New session": try newSession("", options: false),
            "New session with its options": try newSession("Hello", options: true),
            "Take control": SessionCommandArgs.takeControl(id),
            "Resume after a failed Take control": try SessionCommandArgs.resume(parked),
            // Reviews, and a New session in a folder that Claude Code doesn't trust.
            "The trust terminal": PTYManager.trustArguments,
            "Review session": PRSessionArgs.review(
                name: "r-7-review", model: .standard, inputFolder: folder, skills: skills,
                prompt: PRSessionArgs.reviewPrompt(input)),
            "Comment round": round(PRSessionArgs.requestPrompt(input)),
            "Conflict round": round(PRSessionArgs.conflictPrompt(input)),
            "CI round": round(PRSessionArgs.ciPrompt(input)),
            "Daily update": RunArgs.run(
                input: input, folder: folder, skills: skills, settings: settings,
                inventory: inventory),
            "Daily update, the read of the board": RunArgs.run(
                input: input, folder: folder, skills: skills, settings: settings,
                inventory: inventory, step: .board),
            "The check of the ticket tools": RunArgs.inventory(),
            "Ticket edit, the read": TicketJobArgs.prepare(
                key: "ABC-1", field: .criteria, change: "x", settings: settings,
                inventory: inventory),
            "Ticket edit, the write": try #require(
                TicketJobArgs.apply(
                    key: "ABC-1", field: .criteria, expected: "a", new: "b", settings: settings,
                    inventory: inventory)),
            "Module job": JobArgs.arguments(model: .standard),
            "Explain, and the writer of the Daily update": SealedRun.arguments(
                .events, model: .standard),
        ]
    }

    @Test func noStartRunsTheUsersStatusline() throws {
        for (name, arguments) in try Self.starts() {
            #expect(Self.hidesTheStatusline(arguments), "\(name)")
        }
        // The check itself can fail: what Bifrost passed before, and nothing at all.
        let onTheUsersTimer = #"{"statusLine":{"type":"command","command":"true"}}"#
        #expect(!Self.hidesTheStatusline(["--bg", "--settings", onTheUsersTimer]))
        #expect(!Self.hidesTheStatusline([]))
    }

    // Claude Code keeps the settings of the start of a background session, and a flag on its
    // resume would make a copy with another ID.
    @Test func aResumeOfABackgroundSessionPassesNoFlag() throws {
        var parked = SessionRow.test(sessionId: id.text, kind: .owned, state: .parked)
        parked.resumeId = id.text
        #expect(try SessionCommandArgs.resume(parked) == ["--bg", "--resume", id.text])
        #expect(PRSessionArgs.resume(id, prompt: "x") == ["--bg", "--resume", id.text, "x"])
    }

    // The files that run claude. A new one fails here: put what it starts on the list above, then
    // add it. Those with no note start a session or a print run.
    @Test func eachFileThatRunsClaudeIsKnown() throws {
        let known: Set<String> = [
            // The runner of the plugin commands.
            "BifrostApp/Services/AppServices.swift",
            "BifrostDailyUpdate/Services/DailyRunner.swift",
            "BifrostDailyUpdate/Services/InventoryReader.swift",
            "BifrostDailyUpdate/Services/TicketJobRunner.swift",
            "BifrostDailyUpdate/Services/Work/WorkReader.swift",
            "BifrostDailyUpdate/Services/Work/WriterRun.swift",
            // plugin, which starts no session.
            "BifrostLive/Services/PluginCLI.swift",
            "BifrostReviews/Services/ExplainRun.swift",
            "BifrostReviews/Services/PRSessions.swift",
            "BifrostSessions/Services/Actions/SessionActions.swift",
            // agents --json.
            "BifrostSessions/Services/ClaudeCLI.swift",
            // --version.
            "BifrostSessions/Services/ClaudeVersion.swift",
            "BifrostSessions/Services/PTYManager.swift",
            "Heimdall/Services/JobRun.swift",
        ]
        let package = URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let sources = package.appending(path: "Sources", directoryHint: .isDirectory)
        let root = sources.path(percentEncoded: false)
        let files = try #require(
            FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
        var found: Set<String> = []
        for case let file as URL in files where file.pathExtension == "swift" {
            let text = try String(contentsOf: file, encoding: .utf8)
            let runs = text.split(separator: "\n").contains { line in
                !line.trimmingPrefix(while: \.isWhitespace).hasPrefix("//")
                    && (line.contains("claude.run(") || line.contains("claude.path"))
            }
            let path = file.path(percentEncoded: false)
            if runs && !path.contains("/BifrostTestSupport/") {
                found.insert(String(path.dropFirst(root.count)))
            }
        }
        #expect(found == known)
    }
}
