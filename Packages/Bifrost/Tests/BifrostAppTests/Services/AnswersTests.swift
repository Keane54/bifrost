import BifrostFoundation
import BifrostLive
import BifrostSessions
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostReviews
@testable import Heimdall

// The answers of Claude Code, gh and Slack in Answers/, through the parsers that read them in the
// app (Answers/README.md). The tests of each parser make up their own input, which holds what we
// thought the other program says. These files hold what it said.
@Suite("what the other programs say")
struct AnswersTests {
    struct Answer: Decodable, Sendable, CustomTestStringConvertible {
        let file: String
        let from: String
        let version: String
        let how: How
        let reads: String

        enum How: String, Decodable {
            case recorded, shape
            case standIn = "stand-in"
        }

        // The file name without its version and its extension.
        var name: String {
            String(file.prefix { $0 != "@" && $0 != "." })
        }
        var testDescription: String { file }
    }

    private static func folder() throws -> URL {
        try #require(Bundle.module.url(forResource: "Answers", withExtension: nil))
    }

    private static func answers() throws -> [Answer] {
        let index = try Data(contentsOf: folder().appending(path: "index.json"))
        return try JSONDecoder().decode([Answer].self, from: index)
    }

    @Test func everyFileIsInTheIndex() throws {
        let files = try FileManager.default.contentsOfDirectory(atPath: Self.folder().path)
        let answers = try Self.answers()
        expectEqual(
            Set(files).subtracting(["index.json", "README.md"]), Set(answers.map(\.file)))
        // A recording without its version can't say when the answer changed.
        for answer in answers where answer.how == .recorded {
            #expect(!answer.version.isEmpty, "\(answer.file)")
        }
    }

    @Test func bifrostReadsEachAnswer() throws {
        for answer in try Self.answers() {
            let data = try Data(contentsOf: Self.folder().appending(path: answer.file))
            let read = try #require(Self.readers[answer.name], "no parser for \(answer.file)")
            // An answer that a parser refuses is a finding of its own, not the end of the test.
            let result = Result { try read(data) }.mapError { Refused(why: "\($0)") }
            expectEqual(result, .success(answer.reads), "\(answer.file) from \(answer.from)")
        }
    }

    private struct Refused: Error, Equatable {
        let why: String
    }

    // MARK: - The parsers

    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private static let readers: [String: @Sendable (Data) throws -> String] = [
        "claude-version": { data in
            ClaudeCodeVersion(printedIn: text(data)).map { "\($0)" } ?? "no version"
        },
        "claude-agents": { data in
            guard case .parsed(let entries, _) = AgentList(output: text(data)) else {
                return "no list"
            }
            var registry = SessionRegistry(store: RegistryStore(), escalation: .seconds(600))
            registry.applyAgents(entries, sampledAt: 1_793_957_990_000)
            return registry.rows().map { row in
                "\(row.name) " + (row.alert == .none ? "has no box" : "waits for you")
            }.joined(separator: ", ")
        },
        "claude-sealed-run": { data in
            let output = SealedOutput(text(data))
            let start = output.found.isEmpty ? "sealed" : output.found.joined(separator: "; ")
            return (output.hasStart ? start : "no start") + ", " + (output.reply?.text ?? "")
        },
        "claude-plugin-list": { data in
            let items = try PluginText.list(good(data), name: .plugin)
            let ours = items.first { $0["id"]?.string == PluginIDs.live.plugin }
            return ours.map(PluginEntry.init).map {
                ($0.enabled ? "on" : "off") + ", from \($0.folder ?? "nowhere")"
            } ?? "not there"
        },
        "claude-marketplace-list": { data in
            let items = try PluginText.list(good(data), name: .marketplace)
            let ours = items.first { $0["name"]?.string == PluginIDs.live.marketplace }
            return ours.map(MarketplaceEntry.init).map {
                "\(PluginIDs.live.marketplace) at \($0.path ?? "nowhere")"
            } ?? "not there"
        },
        "claude-plugin-install": { data in
            try PluginText.check(good(data))
            return "ok"
        },
        "gh-pr-view": { data in pr(good(data)) },
        "gh-pr-view-none": { data in pr(failed(data)) },
        "gh-logged-out": { data in
            GHRunner.error(of: failed(data)) == .notLoggedIn ? "not logged in" : "something else"
        },
        "slack-callback": { data in
            let sign = SlackSignIn(
                app: .bifrost, redirect: SlackRedirect.uri(for: .development), startedAt: .zero)
            let address = text(data).replacing("STATE", with: sign.state)
            guard let url = URL(string: address), let callback = sign.callback(url) else {
                return "ignored"
            }
            if case .code = callback { return "code" }
            return "refused"
        },
        "slack-oauth-access": { data in
            let grant = try SlackGrant.parse(data, now: now).get()
            return grant.teamName + (grant.problem == nil ? ", as asked" : ", more than asked")
        },
        "slack-refresh": { data in
            let tokens = try SlackTokens.refreshed(data, now: now).get()
            return "\(Int(tokens.expiresAt.timeIntervalSince(now))) s"
        },
        "slack-history": { data in
            let page = try SlackReads.page(data).get()
            let more = page.hasMore && page.cursor != nil ? "more to come" : "the end"
            return "\(page.messages.count) message, \(more)"
        },
    ]

    private static func text(_ data: Data) -> String {
        String(decoding: data, as: UTF8.self).trimmed()
    }

    private static func good(_ data: Data) -> ExecResult {
        ExecResult(.exited(0), stdout: text(data))
    }

    private static func failed(_ data: Data) -> ExecResult {
        ExecResult(.exited(1), stderr: text(data))
    }

    private static func pr(_ result: ExecResult) -> String {
        switch PRLookup.parse(result) {
        case .pr(let number, let title, _, let state): "\(number) \(state) \(title)"
        case .none: "no PR"
        case .unavailable(let reason): reason.text
        }
    }
}
