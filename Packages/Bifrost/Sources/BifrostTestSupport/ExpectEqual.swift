import Foundation
import Testing

// "These two are the same", as a plain function. The compiler expands and checks a macro for each
// #expect, which costs more than the rest of a test does, and this is an ordinary call. It fails
// with both values, and for two lists, sets or dictionaries it says what's missing, what's extra
// and where they first differ. For anything that isn't "the same" use #expect, as it shows the
// parts of any condition.
//
// The file and the line come as four plain values, as #_sourceLocation is a macro too and doubles
// what the call costs to compile. A helper that hands on its caller's line gives sourceLocation.
package func expectEqual<Value: Equatable>(
    _ value: Value, _ other: Value, _ comment: @autoclosure () -> Comment? = nil,
    sourceLocation: SourceLocation? = nil, fileID: String = #fileID,
    filePath: String = #filePath, line: Int = #line, column: Int = #column
) {
    if value == other { return }
    let place =
        sourceLocation
        ?? SourceLocation(fileID: fileID, filePath: filePath, line: line, column: column)
    let lines = [
        Inequality.text(value, other), comment()?.rawValue,
        Inequality.source(place).map { "Check: \($0)" },
    ]
    Issue.record(
        Comment(rawValue: lines.compactMap { $0 }.joined(separator: "\n")), sourceLocation: place)
}

// What to say about two values that aren't equal. It only runs for a check that failed, so it can
// take its time, but not so long over two big lists that the test seems to hang.
package enum Inequality {
    // The most characters of one value, the most of one item in a list, the most items that a
    // line names, and the most pairs of items to compare for what's missing and what's extra.
    private static let valueLimit = 4000
    private static let itemLimit = 300
    private static let itemsNamed = 10
    private static let pairLimit = 250_000

    package static func text(_ first: Any, _ second: Any) -> String {
        let (value, other) = (unwrapped(first), unwrapped(second))
        var lines = ["\(brief(value, valueLimit)) isn't \(brief(other, valueLimit))."]
        if let value = value as? any StringProtocol, let other = other as? any StringProtocol {
            lines += firstDifference(String(value), String(other))
        } else if let value = value as? [AnyHashable: Any], let other = other as? [AnyHashable: Any]
        {
            lines += keyDifferences(value, other)
        } else if let value = value as? Set<AnyHashable>, let other = other as? Set<AnyHashable> {
            lines += named("Missing", sorted(other.subtracting(value).map(\.base)))
            lines += named("Extra", sorted(value.subtracting(other).map(\.base)))
        } else if let value = items(value), let other = items(other) {
            lines += listDifferences(value, other)
        } else if shown(value) == shown(other) {
            lines = [alike(first, second)]
        } else {
            lines += firstDifference(shown(value), shown(other))
        }
        return lines.joined(separator: "\n")
    }

    // The check as the source has it, since the values alone don't say what they're the values of.
    // Nothing when the file isn't there, and the start of it when it's long.
    package static func source(_ place: SourceLocation) -> String? {
        guard let text = try? String(contentsOfFile: place.filePath, encoding: .utf8) else {
            return nil
        }
        var check = ""
        for line in text.split(separator: "\n", omittingEmptySubsequences: false)
            .dropFirst(place.line - 1).prefix(8)
        {
            if let last = check.last, !"([".contains(last) { check += " " }
            check += line.trimmingCharacters(in: .whitespaces)
            let opened = check.count(where: { "([{".contains($0) })
            if opened <= check.count(where: { ")]}".contains($0) }) { break }
        }
        return check.isEmpty ? nil : cut(check, itemLimit)
    }

    // MARK: - The values

    // The value inside an optional, so a failure says 3 and not Optional(3).
    private static func unwrapped(_ value: Any) -> Any {
        let mirror = Mirror(reflecting: value)
        guard mirror.displayStyle == .optional, let inside = mirror.children.first else {
            return value
        }
        return unwrapped(inside.value)
    }

    // A text has its quotes, so white space at its ends shows. The bytes of a Data show as a list,
    // as its own description only counts them.
    private static func shown(_ value: Any) -> String {
        if value is any StringProtocol || value is Character { return String(reflecting: value) }
        if let data = value as? Data { return String(describing: Array(data)) }
        return String(describingForTest: value)
    }

    // A value as it reads, cut when it's long. A text counts its own characters, not its quotes.
    private static func brief(_ value: Any, _ limit: Int) -> String {
        guard let text = (value as? any StringProtocol).map({ String($0) }), text.count > limit
        else {
            return cut(shown(value), limit)
        }
        let start = String(reflecting: String(text.prefix(limit)))
        return "\(start)… (\(text.count) characters in all)"
    }

    private static func cut(_ text: String, _ limit: Int) -> String {
        let count = text.count
        return count <= limit ? text : "\(text.prefix(limit))… (\(count) characters in all)"
    }

    // Two values whose descriptions are the same: the longest description that tells them apart.
    private static func alike(_ value: Any, _ other: Any) -> String {
        for describe in [{ String(reflecting: $0) }, dumped] {
            let (one, two) = (describe(value), describe(other))
            if one != two { return "\(cut(one, valueLimit)) isn't \(cut(two, valueLimit))." }
        }
        return "Both read \(brief(value, valueLimit)), but they aren't equal."
    }

    private static func dumped(_ value: Any) -> String {
        var text = ""
        dump(value, to: &text)
        return text
    }

    // MARK: - Texts

    // Where two texts part, with a little of each around it. Nothing for two short ones, as you
    // can see it, or for two that have nothing in common.
    private static func firstDifference(_ value: String, _ other: String) -> [String] {
        let same = zip(value, other).prefix { $0 == $1 }.count
        guard same > 0, max(value.count, other.count) > 60 else { return [] }
        let lines = value.prefix(same).split(
            omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        let character = "character \((lines.last?.count ?? 0) + 1)"
        let place = lines.count > 1 ? "line \(lines.count), \(character)" : character
        func near(_ text: String) -> String {
            let from = max(0, same - 20)
            let part = String(reflecting: String(text.dropFirst(from).prefix(60)))
            return (from > 0 ? "…" : "") + part + (text.count > from + 60 ? "…" : "")
        }
        return ["They first differ at \(place): \(near(value)) isn't \(near(other))."]
    }

    // MARK: - Collections

    // The items of an array, a slice of one or a Data, or nil for anything else.
    private static func items(_ value: Any) -> [Any]? {
        if let data = value as? Data { return Array(data) }
        let mirror = Mirror(reflecting: value)
        return mirror.displayStyle == .collection ? mirror.children.map(\.value) : nil
    }

    private static func listDifferences(_ value: [Any], _ other: [Any]) -> [String] {
        let start = zip(value, other).prefix { same($0, $1) }.count
        let end = zip(value.dropFirst(start).reversed(), other.dropFirst(start).reversed())
            .prefix { same($0, $1) }.count
        let changed = value.dropFirst(start).dropLast(end)
        var missing = Array(other.dropFirst(start).dropLast(end))
        var lines: [String] = []
        if changed.count * missing.count <= pairLimit {
            var extra: [Any] = []
            for item in changed {
                if let index = missing.firstIndex(where: { same(item, $0) }) {
                    missing.remove(at: index)
                } else {
                    extra.append(item)
                }
            }
            lines += named("Missing", missing) + named("Extra", extra)
            if lines.isEmpty { lines = ["They have the same items in another order."] }
        }
        func item(_ list: [Any]) -> String {
            start < list.count ? brief(list[start], itemLimit) : "the end"
        }
        return lines + ["They first differ at [\(start)]: \(item(value)) isn't \(item(other))."]
    }

    private static func keyDifferences(
        _ value: [AnyHashable: Any], _ other: [AnyHashable: Any]
    ) -> [String] {
        func pairs(_ from: [AnyHashable: Any], without: [AnyHashable: Any]) -> [String] {
            from.filter { without[$0.key] == nil }
                .map { "\(shown($0.key.base)): \(brief($0.value, itemLimit))" }.sorted()
        }
        let changed = value.compactMap { key, item -> String? in
            guard let wanted = other[key], !same(item, wanted) else { return nil }
            let (one, two) = (brief(item, itemLimit), brief(wanted, itemLimit))
            return "\(shown(key.base)): \(one) isn't \(two)"
        }.sorted()
        return line("Missing", pairs(other, without: value))
            + line("Extra", pairs(value, without: other)) + line("Different", changed)
    }

    private static func sorted(_ items: [Any]) -> [Any] {
        items.sorted { shown($0) < shown($1) }
    }

    private static func named(_ name: String, _ items: [Any]) -> [String] {
        line(name, items.prefix(itemsNamed).map { brief($0, itemLimit) }, of: items.count)
    }

    private static func line(_ name: String, _ texts: [String], of count: Int? = nil) -> [String] {
        if texts.isEmpty { return [] }
        let more = (count ?? texts.count) - min(texts.count, itemsNamed)
        let list = texts.prefix(itemsNamed).joined(separator: ", ")
        return ["\(name): \(list)" + (more > 0 ? " and \(more) more" : "")]
    }

    // Whether two items are equal, or read the same when their type isn't Equatable.
    private static func same(_ value: Any, _ other: Any) -> Bool {
        func equal<Item: Equatable>(_ item: Item) -> Bool { (other as? Item) == item }
        guard let item = value as? any Equatable else { return shown(value) == shown(other) }
        return equal(item)
    }
}
