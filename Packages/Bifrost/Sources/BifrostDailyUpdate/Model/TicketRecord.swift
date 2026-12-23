import BifrostFoundation
import Foundation

// What an apply job really did on the board (docs/behaviour/reviews.md, "Checking the write"). Its
// claude run prints every step as a line of JSON (stream-json), written by Claude Code and not by
// the model: what went to each tool, and what came back. The board's text is in here, so a record
// is only ever kept in memory.
package struct TicketRecord: Sendable {
    package struct Call: Sendable {
        package var tool: String
        package var input: JSONValue
        // The text that came back, or nil when the run ended before anything did.
        package var answer: String?
        // The tool said it didn't work, or the run wasn't allowed to call it.
        package var failed = false
    }

    // The most bytes of a run with its steps, which holds every ticket the job read.
    package static let maxOutput = 16 * 1_048_576

    package var calls: [Call] = []
    // The last line with a result, which is what --output-format json prints by itself.
    package var reply = Data()

    package init() {}

    // The record of what the run printed, off the main actor, as it can be long.
    @concurrent package static func read(_ output: String) async -> TicketRecord {
        TicketRecord(output)
    }

    // A line that was cut off by the end of the run is left out.
    package init(_ output: String) {
        let decoder = JSONDecoder()
        var places: [String: Int] = [:]
        for line in output.split(separator: "\n")
        where line.contains("\"tool_") || line.contains("\"result\"") {
            let data = Data(line.utf8)
            guard let fields = (try? decoder.decode(JSONValue.self, from: data))?.object else {
                continue
            }
            let type = fields["type"]?.string
            if type == "result" { reply = data }
            guard type == "assistant" || type == "user" else { continue }
            for block in fields["message"]?.object?["content"]?.array ?? [] {
                guard let block = block.object else { continue }
                switch (type, block["type"]?.string) {
                case ("assistant", "tool_use"):
                    guard let id = block["id"]?.string, let tool = block["name"]?.string else {
                        continue
                    }
                    places[id] = calls.count
                    calls.append(Call(tool: tool, input: block["input"] ?? .null))
                case ("user", "tool_result"):
                    guard let place = block["tool_use_id"]?.string.flatMap({ places[$0] }) else {
                        continue
                    }
                    calls[place].answer = Self.text(block["content"])
                    calls[place].failed = block["is_error"] == .bool(true)
                default: continue
                }
            }
        }
    }

    // The content of a tool's result: a text, or a list of blocks with the texts among them.
    private static func text(_ content: JSONValue?) -> String {
        content?.string
            ?? (content?.array ?? []).compactMap { $0.object?["text"]?.string }
            .joined(separator: "\n")
    }
}

// Whether an apply job wrote what the user approved. That takes both the job saying so and a record
// in which every write matches. The record alone isn't enough, as many tools put a refusal into
// words with no error flag, which the job understands and this doesn't. It only compares texts, so
// anything it can't confirm is unchecked, such as HTML or a ticket that can't be told. A write
// matches when one argument is the approved text, and only the kind of line break and blank space
// at either end don't count. For a board that keeps the field inside a longer text, the argument is
// that text as the board returned it, with the approved part changed and nothing else. Acceptance
// criteria that went by themselves need a sign that the board keeps them by themselves too.
package struct TicketWriteCheck: Sendable {
    package var key: String
    package var field: BoardField
    // The field's write tool, by its full name.
    package var tool: String
    package var expected: String
    package var new: String

    package init(key: String, field: BoardField, tool: String, expected: String, new: String) {
        self.key = key
        self.field = field
        self.tool = tool
        self.expected = Self.plain(expected)
        self.new = Self.plain(new)
    }

    // What the job said only stands by itself when nothing was written. A job that failed, ran out
    // of time or was stopped after a write is unchecked, and one that says written with no write
    // needs the board to have shown the new text already.
    @concurrent package func outcome(
        of record: TicketRecord, said: Result<BoardWrite, TicketJobFailure>
    ) async -> Result<BoardWrite, TicketJobFailure> {
        var matches: [Bool] = []
        for (place, call) in record.calls.enumerated() where call.tool == tool && !call.failed {
            matches.append(isMatch(call, after: record.calls[..<place].filter(isRead)))
        }
        guard case .success(.written) = said else {
            return matches.isEmpty ? said : .success(.unchecked)
        }
        if !matches.isEmpty {
            return .success(matches.allSatisfy { $0 } ? .written : .unchecked)
        }
        let held = record.calls.contains { call in
            guard isRead(call), let answer = call.answer else { return false }
            return Self.names(key, in: answer) && Self.values(answer).contains(new)
        }
        return .success(held ? .written : .unchecked)
    }

    private func isRead(_ call: TicketRecord.Call) -> Bool {
        call.tool != tool && !call.failed && call.answer != nil
    }

    private func isMatch(_ write: TicketRecord.Call, after reads: [TicketRecord.Call]) -> Bool {
        guard write.answer != nil else { return false }
        let answers = reads.compactMap(\.answer)
        let held = answers.flatMap(Self.values)
        let sent = Self.scalars(write.input)
        guard let place = sent.firstIndex(where: { isApproved($0, held) }) else { return false }
        var rest = sent.map(\.text)
        rest.remove(at: place)
        return isTicket(rest, answers)
    }

    // The approved text by itself goes only when the board didn't show the old one inside a longer
    // text, which it may have replaced as a whole. Many boards keep the acceptance criteria in the
    // description, so those also need the board to have shown the old ones by themselves, or an
    // argument that's named after them.
    private func isApproved(_ sent: Argument, _ held: [String]) -> Bool {
        let text = Self.plain(sent.text)
        let longer =
            expected.isEmpty ? [] : held.filter { $0 != expected && $0.contains(expected) }
        if text == new {
            if !expected.isEmpty, held.contains(expected) { return true }
            return longer.isEmpty
                && (field != .criteria || sent.name.localizedCaseInsensitiveContains("criteria"))
        }
        return longer.contains { whole in
            let parts = whole.components(separatedBy: expected)
            return parts.count == 2 && parts.joined(separator: new) == text
        }
    }

    // Whether the other arguments say it's this ticket: by its key, or by an ID of the board's own
    // that came back together with the key. Another ticket's key isn't taken for such an ID.
    private func isTicket(_ arguments: [String], _ answers: [String]) -> Bool {
        if arguments.contains(where: { Self.names(key, in: $0) }) { return true }
        let ids = arguments.filter { text in
            text.contains(where: \.isNumber) && !text.contains(where: \.isWhitespace)
        }
        guard !ids.isEmpty, !ids.contains(where: { $0.wholeMatch(of: /[A-Za-z]\w*-\d+/) != nil })
        else { return false }
        let ours = answers.filter { Self.names(key, in: $0) }
        return ids.allSatisfy { id in ours.contains { $0.contains(id) } }
    }

    // MARK: - Texts

    private static func plain(_ text: String) -> String {
        text.replacing("\r\n", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // Whether the key is in the text as a whole, so PTF-80 isn't in PTF-808.
    private static func names(_ key: String, in text: String) -> Bool {
        text.split { !$0.isLetter && !$0.isNumber && $0 != "-" && $0 != "_" }
            .contains { $0.caseInsensitiveCompare(key) == .orderedSame }
    }

    // Every text of an answer that's JSON. Any other answer is a page with the fields somewhere in
    // it, which says nothing about where one begins or ends.
    private static func values(_ answer: String) -> [String] {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(answer.utf8)),
            value.object != nil || value.array != nil
        else { return [] }
        return scalars(value).map { plain($0.text) }
    }

    // A text or number of a value, with the name of the field it's in, or "" outside any.
    private struct Argument {
        var name: String
        var text: String
    }

    // Every text and number in the value.
    private static func scalars(_ value: JSONValue, name: String = "") -> [Argument] {
        switch value {
        case .string(let text): [Argument(name: name, text: text)]
        case .int(let number): [Argument(name: name, text: String(number))]
        case .object(let fields):
            fields.flatMap { scalars($0.value, name: $0.key) }
        case .array(let items): items.flatMap { scalars($0, name: name) }
        case .double, .bool, .null: []
        }
    }
}
