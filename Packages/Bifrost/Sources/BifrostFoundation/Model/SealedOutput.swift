// What a sealed run printed, one JSON event a line. Its first event says which tools, servers and
// plugins it started with, and nothing of the answer is used unless that's none of them but the
// CLI's own plugins. It only tells afterwards: what keeps them out is the arguments (SealedRun).
import Foundation

package struct SealedOutput: Sendable, Equatable {
    package struct Reply: Sendable, Equatable {
        package var isError: Bool
        // nil when the result has no text.
        package var text: String?
    }

    // False when no event says what the run started with.
    package private(set) var hasStart = false
    // What it started with and shouldn't have, for the Event log. Empty when it had nothing.
    package private(set) var found: [String] = []
    package private(set) var reply: Reply?

    private static let parts = [
        ("tools", "tools"), ("mcp_servers", "servers"), ("plugins", "plugins"),
    ]

    // An event that reads turns down counts as one that isn't there.
    package init(_ stdout: String, reads: (Data) -> Bool = { _ in true }) {
        // Only an LF ends an event, as a text in one can hold other line breaks.
        for line in stdout.split(separator: "\n") {
            let data = Data(line.utf8)
            guard reads(data), let event = try? JSONDecoder().decode(JSONValue.self, from: data),
                let fields = event.object
            else { continue }
            switch (fields["type"]?.string, fields["subtype"]?.string) {
            case ("system", "init"):
                hasStart = true
                found += Self.parts.compactMap { Self.found(fields[$0], $1) }
            case ("result", _):
                guard case .bool(let isError)? = fields["is_error"] else { continue }
                reply = Reply(isError: isError, text: fields["result"]?.string)
            default: break
            }
        }
    }

    // nil for an empty list. A list that isn't there says nothing, so it isn't an empty one.
    private static func found(_ value: JSONValue?, _ what: String) -> String? {
        guard let all = value?.array else { return "\(what) unknown" }
        let list = all.filter { !isBuiltInPlugin($0) }
        if list.isEmpty { return nil }
        let names = list.prefix(5).map { $0.string ?? $0.object?["name"]?.string ?? "?" }
        let more = list.count > 5 ? " and \(list.count - 5) more" : ""
        return "\(what): \(names.joined(separator: ", "))\(more)"
    }

    // Claude Code 2.1.357 lists seven plugins of its own in every run, --safe-mode too. They're
    // part of the CLI, and a tool or a server from one would still show up in the other lists.
    private static func isBuiltInPlugin(_ entry: JSONValue) -> Bool {
        guard let fields = entry.object, let name = fields["name"]?.string else { return false }
        return fields["source"]?.string == "\(name)@builtin"
    }
}
