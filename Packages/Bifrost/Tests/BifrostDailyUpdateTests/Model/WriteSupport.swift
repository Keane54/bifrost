import BifrostFoundation
import BifrostSessions
import BifrostTestSupport
import Foundation

@testable import BifrostDailyUpdate

// The made-up work of the writer's tests, and an agent that answers what a test tells it to.

// A piece whose facts are what the test names. The others aren't known.
func piece(
    _ id: String, _ what: String = "Renew a loan on a phone", yes: [FactName] = [],
    no: [FactName] = [], area: String? = "area-1"
) -> Piece {
    var piece = Piece(keys: [id], kind: .work, area: area, what: what)
    for name in yes { piece.facts.set(name, Fact(.yes, "a test", at: wednesday(8, 0))) }
    for name in no { piece.facts.set(name, Fact(.no, "a test")) }
    piece.pushed = .yes
    piece.news = [.newWork]
    return piece
}

func sentence(
    _ text: String, _ work: [String] = [], heading: Int = 0, id: String? = nil
) -> DraftSentence {
    DraftSentence(id: id ?? text, heading: heading, text: text, work: work)
}

let threeHeadings = DraftTemplate(
    "**Todays update**\n\n**What's moved**\n\n**What's blocked or at risk?**\n\n"
        + "**What's next**\n")

// The CLI with no process: it answers each sealed run with the next of its replies, and keeps the
// commands.
final class MadeUpAgent: CommandRunner {
    static let start =
        #"{"type":"system","subtype":"init","tools":[],"mcp_servers":[],"plugins":[]}"#

    let commands = Recorder<Command>()
    private let replies: [String]
    private let start: String

    init(_ replies: [String], start: String = MadeUpAgent.start) {
        self.replies = replies
        self.start = start
    }

    // What went in on stdin, one text for each run.
    var texts: [String] {
        commands.values.compactMap(\.input).map { String(decoding: $0, as: UTF8.self) }
    }

    func run(_ command: Command) async -> ExecResult {
        if command.arguments == ["--version"] {
            return ExecResult(.exited(0), stdout: "2.1.318 (Claude Code)\n")
        }
        let index = commands.values.count
        commands.record(command)
        guard replies.indices.contains(index) else {
            return ExecResult(.exited(1), stderr: "No more replies.\n")
        }
        let result: JSONValue = .object([
            "type": "result", "subtype": "success", "is_error": .bool(false),
            "result": .string(replies[index]),
        ])
        let line = (try? JSONEncoder().encode(result)).map { String(decoding: $0, as: UTF8.self) }
        return ExecResult(.exited(0), stdout: "\(start)\n\(line ?? "")\n")
    }
}

// The answer of the writer for one area: the sentences of each heading, each with its work.
func writerReply(
    _ sections: [[(String, [String])]], area: String = "area-1", from first: Int = 0
) -> String {
    let list = sections.enumerated().map { index, sentences in
        JSONValue.object([
            "heading": .int(first + index), "form": "text",
            "sentences": .array(
                sentences.map { text, work in
                    .object(["text": .string(text), "work": .array(work.map(JSONValue.string))])
                }),
        ])
    }
    return reply([
        "version": 1,
        "areas": .array([.object(["id": .string(area), "sections": .array(list)])]),
    ])
}

func fixReply(_ sentences: [(id: String, text: String, work: [String])]) -> String {
    reply([
        "version": 1,
        "sentences": .array(
            sentences.map {
                .object([
                    "id": .string($0.id), "text": .string($0.text),
                    "work": .array($0.work.map(JSONValue.string)),
                ])
            }),
    ])
}

private func reply(_ fields: [String: JSONValue]) -> String {
    let data = try? JSONEncoder().encode(JSONValue.object(fields))
    return data.map { String(decoding: $0, as: UTF8.self) } ?? ""
}
