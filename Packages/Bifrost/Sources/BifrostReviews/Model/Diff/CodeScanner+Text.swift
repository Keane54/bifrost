// The two kinds of file that aren't code: YAML goes by its lines, and HTML and XML by their tags.

enum YAMLScanner {
    // The name before a colon, a comment, a text in quotes, a number and a block of text.
    static func scan(_ bytes: [UInt8]) -> [CodeMark] {
        var marks: [CodeMark] = []
        var start = 0
        // The indent of the line whose text goes on in the lines below it, after "|" or ">".
        var block: Int?
        while start < bytes.count {
            let end = bytes[start...].firstIndex(of: .newline) ?? bytes.count
            defer { start = end + 1 }
            guard let first = bytes[start..<end].firstIndex(where: { !$0.isBlank }) else {
                continue
            }
            if let indent = block {
                if first - start > indent {
                    marks.append(CodeMark(start: first, end: end, kind: .string))
                    continue
                }
                block = nil
            }
            if line(bytes, first, end, &marks) { block = first - start }
        }
        return marks
    }

    // True when a block of text comes after it.
    private static func line(
        _ bytes: [UInt8], _ first: Int, _ end: Int, _ marks: inout [CodeMark]
    ) -> Bool {
        var at = first
        while at + 1 < end, bytes[at] == UInt8(ascii: "-"), bytes[at + 1].isBlank {
            at = bytes[at + 1..<end].firstIndex { !$0.isBlank } ?? end
        }
        if let key = key(bytes, at, end) {
            marks.append(CodeMark(start: at, end: key, kind: .keyword))
            at = key + 1
        }
        // A comma or a colon only starts another value inside [ ] and { }.
        var (startsValue, isList) = (true, false)
        while at < end {
            let byte = bytes[at]
            let afterBlank = at == first || bytes[at - 1].isBlank
            if byte == UInt8(ascii: "#"), afterBlank {
                marks.append(CodeMark(start: at, end: end, kind: .comment))
                return false
            }
            if startsValue, byte == UInt8(ascii: "|") || byte == UInt8(ascii: ">") {
                return !bytes[at..<end].contains { $0.isWord && !$0.isDigit && $0 != 0x23 }
            }
            if startsValue, byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") {
                if let close = quoteEnd(bytes, at, end) {
                    let isKey = close < end && bytes[close] == UInt8(ascii: ":")
                    marks.append(CodeMark(start: at, end: close, kind: isKey ? .keyword : .string))
                    at = close
                    continue
                }
            }
            if startsValue, byte.isWord || byte == UInt8(ascii: "-") {
                let stop =
                    bytes[at..<end].firstIndex { $0.isBlank || ",]}".utf8.contains($0) } ?? end
                if let kind = kind(bytes[at..<stop]) {
                    marks.append(CodeMark(start: at, end: stop, kind: kind))
                }
                startsValue = false
                at = stop
                continue
            }
            if startsValue, "[{".utf8.contains(byte) { isList = true }
            if !byte.isBlank { startsValue = isList && "[{,:".utf8.contains(byte) }
            at += 1
        }
        return false
    }

    // The end of "name" in "name: value".
    private static func key(_ bytes: [UInt8], _ start: Int, _ end: Int) -> Int? {
        guard start < end, !"#\"'[{|>&*!%@`".utf8.contains(bytes[start]) else { return nil }
        for at in start..<end {
            if bytes[at] == UInt8(ascii: ":"), at + 1 == end || bytes[at + 1].isBlank { return at }
            if bytes[at] == UInt8(ascii: "#"), bytes[at - 1].isBlank { return nil }
        }
        return nil
    }

    private static func quoteEnd(_ bytes: [UInt8], _ start: Int, _ end: Int) -> Int? {
        var at = start + 1
        while at < end {
            if bytes[at] == UInt8(ascii: "\\"), bytes[start] == UInt8(ascii: "\"") {
                at += 1
            } else if bytes[at] == bytes[start] {
                return at + 1
            }
            at += 1
        }
        return nil
    }

    private static func kind(_ value: ArraySlice<UInt8>) -> CodeKind? {
        if ["true", "false", "null"].contains(where: { value.elementsEqual($0.utf8) }) {
            return .keyword
        }
        guard value.contains(where: \.isDigit) else { return nil }
        return value.allSatisfy { $0.isDigit || "-._".utf8.contains($0) } ? .number : nil
    }
}

enum MarkupScanner {
    // The comments, the names of the tags and the texts in quotes inside a tag. What's in a script
    // or a style stays plain.
    static func scan(_ bytes: [UInt8]) -> [CodeMark] {
        var marks: [CodeMark] = []
        var at = 0
        func find(_ text: String, from place: Int) -> Int? {
            let text = Array(text.utf8)
            var place = place
            while place + text.count <= bytes.count {
                if bytes[place] == text[0], bytes[place..<place + text.count].elementsEqual(text) {
                    return place
                }
                place += 1
            }
            return nil
        }
        // Whether one that starts after this place can still have an end.
        var (hasComments, hasRaw) = (true, true)
        while let start = bytes[at...].firstIndex(of: UInt8(ascii: "<")) {
            at = start + 1
            if hasComments, bytes[start...].starts(with: "<!--".utf8) {
                hasComments = false
                if let end = find("-->", from: start + 4) {
                    marks.append(CodeMark(start: start, end: end + 3, kind: .comment))
                    (at, hasComments) = (end + 3, true)
                }
                continue
            }
            if at < bytes.count, "/!?".utf8.contains(bytes[at]) { at += 1 }
            guard at < bytes.count, bytes[at].isWord, !bytes[at].isDigit else { continue }
            let end =
                bytes[at...].firstIndex { !$0.isWord && !"-:.".utf8.contains($0) } ?? bytes.count
            let name = bytes[at..<end]
            marks.append(CodeMark(start: at, end: end, kind: .keyword))
            at = end
            tag(bytes, &at, &marks)
            guard hasRaw, bytes[start + 1] != UInt8(ascii: "/"), bytes[at - 1] == UInt8(ascii: ">")
            else { continue }
            for raw in ["script", "style"] where name.elementsEqual(raw.utf8) {
                let end = find("</" + raw, from: at)
                (at, hasRaw) = (end ?? at, end != nil)
            }
        }
        return marks
    }

    // To the end of the tag, or to where another one starts when it has no end.
    private static func tag(_ bytes: [UInt8], _ at: inout Int, _ marks: inout [CodeMark]) {
        while at < bytes.count {
            let byte = bytes[at]
            if byte == UInt8(ascii: "<") { return }
            at += 1
            if byte == UInt8(ascii: ">") { return }
            guard byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") else { continue }
            // A quote with no end before the next tag starts nothing.
            let end = bytes[at...].firstIndex { $0 == byte || $0 == UInt8(ascii: "<") }
            guard let end, bytes[end] == byte else { continue }
            marks.append(CodeMark(start: at - 1, end: end + 1, kind: .string))
            at = end + 1
        }
    }
}
