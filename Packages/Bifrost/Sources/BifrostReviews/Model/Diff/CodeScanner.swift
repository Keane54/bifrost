// Finds the comments, strings, numbers and words of a file by the table of its language
// (CodeLanguage). It knows no grammar. What keeps a mistake small is that nothing may stay open: a
// string or a comment without an end isn't one, and the scan goes back to where it began.

// A place in the bytes of a file.
struct CodeMark: Equatable {
    let start: Int
    let end: Int
    let kind: CodeKind
}

struct CodeScanner {
    // A string that's open. brackets counts the ones that are open in its "${", and 0 is the
    // string itself.
    private struct Open {
        let string: Int
        let start: Int
        let marks: Int
        // Where the part of it that isn't marked yet starts.
        var from: Int
        var brackets = 0
    }

    private let language: CodeLanguage
    private let bytes: [UInt8]
    private var at = 0
    private(set) var marks: [CodeMark] = []
    private var open: [Open] = []
    // For each kind of string: it has no end before this place, so nothing opens it until then.
    private var noEnd: [Int]
    // For each kind of string: it has to end on its own line.
    private var endsOnLine: [Bool]
    private var noCommentEnd: Set<Int> = []
    private var noRegexUntil = 0
    private var heredocs: [[UInt8]]? = []
    // The last byte that isn't a space, or 0 at the start of a line, and whether a keyword ended
    // there.
    private var last: UInt8 = 0
    private var afterKeyword = false

    init(_ language: CodeLanguage, _ bytes: [UInt8]) {
        self.language = language
        self.bytes = bytes
        noEnd = language.strings.map { _ in 0 }
        endsOnLine = language.strings.map { !$0.manyLines }
        if has("#!/") { mark(0, lineEnd(0), .comment) }
        if let code = language.codeStart { skip(to: code) }
    }

    mutating func run() -> [CodeMark] {
        while true {
            while at < bytes.count {
                if let top = open.last, top.brackets == 0 { inString(top) } else { inCode() }
            }
            guard let first = open.first else { return marks }
            // The file ended in a string. It's read again as if that had to end on its line.
            if !stopAtLineEnd() {
                endsOnLine[first.string] = true
                goBack(to: 0)
            }
        }
    }

    // MARK: - Strings

    private mutating func inString(_ top: Open) {
        let string = language.strings[top.string]
        while at < bytes.count {
            let byte = bytes[at]
            // Before the escape, as Swift's "\(" starts with one.
            if let inside = string.inside, byte == inside[0], has(inside) {
                at += inside.count
                marks.append(CodeMark(start: top.from, end: at, kind: .string))
                open[open.count - 1].brackets = 1
                (last, afterKeyword) = (inside[inside.count - 1], false)
                return
            } else if byte == string.escape {
                at += 2
            } else if byte == string.end[0], has(string.end) {
                let end = at + string.end.count
                if string.isDoubled, has(string.end, at: end) {
                    at = end + string.end.count
                    continue
                }
                open.removeLast()
                mark(top.from, end, isKey(end) ? .keyword : .string)
                (last, afterKeyword) = (string.end[0], false)
                return
            } else if byte == .newline, stopAtLineEnd() {
                return
            } else {
                at += 1
            }
        }
        at = bytes.count
    }

    // JSON has its names in quotes.
    private func isKey(_ end: Int) -> Bool {
        guard language.hasQuotedKeys else { return false }
        return next(after: end) == UInt8(ascii: ":")
    }

    // True when a string was open that had to end on this line. It's left plain.
    private mutating func stopAtLineEnd() -> Bool {
        guard let index = open.firstIndex(where: { endsOnLine[$0.string] }) else { return false }
        let string = open[index].string
        noEnd[string] = at
        goBack(to: index)
        at += language.strings[string].start.count
        return true
    }

    private mutating func goBack(to index: Int) {
        at = open[index].start
        marks.removeSubrange(open[index].marks...)
        open.removeSubrange(index...)
        heredocs = heredocs == nil ? nil : []
    }

    private mutating func opensString() -> Bool {
        // Deeper than this is a mistake, or somebody trying.
        guard open.count < 32 else { return false }
        for (index, string) in language.strings.enumerated()
        where at >= noEnd[index] && has(string.start) {
            if string.notAfterWord, at > 0, bytes[at - 1].isWord { continue }
            if string.isCharacter, !isCharacter(at) { continue }
            open.append(Open(string: index, start: at, marks: marks.count, from: at))
            at += string.start.count
            return true
        }
        return false
    }

    // 'a' and '\n' but not the lifetime 'a of Rust.
    private func isCharacter(_ start: Int) -> Bool {
        guard start + 2 < bytes.count else { return false }
        if bytes[start + 1] == UInt8(ascii: "\\") { return true }
        var end = start + 2
        while end < bytes.count, bytes[end] & 0xC0 == 0x80 { end += 1 }
        return end < bytes.count && bytes[end] == UInt8(ascii: "'")
    }

    // MARK: - Code

    private mutating func inCode() {
        let byte = bytes[at]
        if byte == .newline {
            if stopAtLineEnd() { return }
            at += 1
            (last, afterKeyword) = (0, false)
            if heredocs?.isEmpty == false { readHeredocs() }
            return
        }
        if byte.isBlank {
            at += 1
            return
        }
        if language.starts[Int(byte)] {
            if comment() || heredoc() || opensString() || regex() { return }
            if let end = language.codeEnd, open.isEmpty, has(end), let start = language.codeStart {
                skip(to: start)
                return
            }
        }
        if byte.isDigit { return number() }
        if byte.isWord || language.sigils.contains(byte) { return word() }
        if let top = open.last, let inside = language.strings[top.string].inside {
            let opening = inside[inside.count - 1]
            if byte == opening {
                open[open.count - 1].brackets += 1
            } else if byte == (opening == UInt8(ascii: "(") ? UInt8(ascii: ")") : UInt8(ascii: "}"))
            {
                open[open.count - 1].brackets -= 1
                open[open.count - 1].from = at
            }
        }
        // An escaped quote in a shell script opens nothing.
        if byte == UInt8(ascii: "\\"), at + 1 < bytes.count, bytes[at + 1] != .newline { at += 1 }
        at += 1
        (last, afterKeyword) = (byte, false)
        if language.hasTags { skipText(after: byte) }
    }

    // The text between two tags of JSX, so "Sign in with this" has no keywords. It starts right
    // after a ">" or a "}" and has nothing in it that code would have before the next tag.
    private mutating func skipText(after byte: UInt8) {
        let isTag = byte == UInt8(ascii: ">")
        guard isTag || byte == UInt8(ascii: "}"), at < bytes.count else { return }
        if isTag {
            let before = at > 1 ? bytes[at - 2] : .newline
            if before.isBlank || before == UInt8(ascii: "=") || bytes[at].isBlank { return }
        }
        let end = bytes[at...].firstIndex { ";=(){}[]:|&<>".utf8.contains($0) }
        guard let end, end + 1 < bytes.count else { return }
        let isEnd = bytes[end] == UInt8(ascii: "<") && bytes[end + 1] == UInt8(ascii: "/")
        let isNext =
            bytes[end] == UInt8(ascii: "{")
            || (bytes[end] == UInt8(ascii: "<") && bytes[end + 1].isWord)
        // Inside a "${" the line may have to end the string.
        if isEnd || (isTag && isNext), open.isEmpty { at = end }
    }

    private mutating func comment() -> Bool {
        for (index, comment) in language.comments.enumerated() where has(comment.start) {
            let before = at > 0 ? bytes[at - 1] : .newline
            // The address of an unquoted link isn't a comment, and neither is $# in a shell.
            if before == UInt8(ascii: ":") && comment.start == [0x2F, 0x2F] { continue }
            if comment.afterSpace, !before.isBlank, before != .newline, !";(".utf8.contains(before)
            {
                continue
            }
            if comment.startsLine, before != .newline { continue }
            let end: Int
            if let close = comment.end {
                guard !noCommentEnd.contains(index) else { continue }
                guard let found = commentEnd(comment, close) else {
                    noCommentEnd.insert(index)
                    continue
                }
                end = found
            } else {
                if let not = comment.notBefore, has(not, at: at + 1) { continue }
                end = lineEnd(at)
            }
            mark(at, end, .comment)
            return true
        }
        return false
    }

    private func commentEnd(_ comment: CodeLanguage.Comment, _ close: [UInt8]) -> Int? {
        var (place, depth) = (at + comment.start.count, 1)
        while place < bytes.count {
            if has(close, at: place) {
                place += close.count
                depth -= 1
                if depth == 0 { return place }
            } else if comment.isNested, has(comment.start, at: place) {
                place += comment.start.count
                depth += 1
            } else {
                place += 1
            }
        }
        return nil
    }

    // A slash that can't be a division, with another one on its line.
    private mutating func regex() -> Bool {
        guard language.hasRegex, bytes[at] == UInt8(ascii: "/"), at >= noRegexUntil else {
            return false
        }
        let isArrow = last == UInt8(ascii: ">") && marksArrow
        guard afterKeyword || isArrow || last == 0 || "(,=:[!&|?{;~+*%^".utf8.contains(last) else {
            return false
        }
        var (end, inClass) = (at + 1, false)
        while end < bytes.count, bytes[end] != .newline {
            switch bytes[end] {
            case UInt8(ascii: "\\"): end += 1
            case UInt8(ascii: "["): inClass = true
            case UInt8(ascii: "]"): inClass = false
            case UInt8(ascii: "/") where !inClass:
                end += 1
                while end < bytes.count, bytes[end].isWord { end += 1 }
                mark(at, end, .string)
                (last, afterKeyword) = (UInt8(ascii: "/"), false)
                return true
            default: break
            }
            end += 1
        }
        noRegexUntil = end
        return false
    }

    // The last two bytes before the spaces are "=>".
    private var marksArrow: Bool {
        guard let end = bytes[..<at].lastIndex(where: { !$0.isBlank }), end > 0 else {
            return false
        }
        return bytes[end - 1] == UInt8(ascii: "=")
    }

    private mutating func number() {
        let start = at
        let isPrefixed =
            bytes[at] == UInt8(ascii: "0") && at + 1 < bytes.count
            && "xXbBoO".utf8.contains(bytes[at + 1])
        var isNumber = true
        if isPrefixed {
            while at < bytes.count, bytes[at].isWord { at += 1 }
        } else {
            digits()
            while has(UInt8(ascii: "."), at: at), at + 1 < bytes.count, bytes[at + 1].isDigit {
                at += 1
                digits()
            }
            if has(UInt8(ascii: "e"), at: at) || has(UInt8(ascii: "E"), at: at) {
                let sign = at + 1 < bytes.count && "+-".utf8.contains(bytes[at + 1]) ? 2 : 1
                if at + sign < bytes.count, bytes[at + sign].isDigit {
                    at += sign
                    digits()
                }
            }
            // 10px, 1u32 and 5L are numbers. The start of a commit's ID isn't.
            let suffix = at
            while at < bytes.count, isInWord(bytes[at]) { at += 1 }
            let letters = bytes[suffix..<at].prefix { !$0.isDigit }
            let rest = bytes[(suffix + letters.count)..<at]
            isNumber = letters.count <= 4 && rest.count <= 3 && rest.allSatisfy(\.isDigit)
        }
        if isNumber { marks.append(CodeMark(start: start, end: at, kind: .number)) }
        (last, afterKeyword) = (UInt8(ascii: "0"), false)
    }

    private mutating func digits() {
        while at < bytes.count {
            let isQuoted =
                language.hasQuotesInNumbers && bytes[at] == UInt8(ascii: "'")
                && at + 1 < bytes.count && bytes[at + 1].isDigit
            guard bytes[at].isDigit || bytes[at] == UInt8(ascii: "_") || isQuoted else { return }
            at += 1
        }
    }

    private func isInWord(_ byte: UInt8) -> Bool { byte.isWord || language.inWords.contains(byte) }

    private mutating func word() {
        let start = at
        at += 1
        while at < bytes.count, isInWord(bytes[at]) { at += 1 }
        let kind = kind(start)
        if let kind { marks.append(CodeMark(start: start, end: at, kind: kind)) }
        (last, afterKeyword) = (UInt8(ascii: "a"), kind == .keyword)
    }

    private func kind(_ start: Int) -> CodeKind? {
        let first = bytes[start]
        if !first.isWord { return at > start + 1 ? .keyword : nil }
        // A "$(" in a shell is a command, and "$(" of jQuery looks the same.
        guard first < 0x80, first != UInt8(ascii: "$") else { return nil }
        let isCall = has(UInt8(ascii: "("), at: at)
        // No keyword is as long as this.
        guard at - start <= 24 else { return isCall ? .function : nil }
        let isMember = last == UInt8(ascii: ".") && !(start > 1 && bytes[start - 2] == last)
        let text = String(decoding: bytes[start..<at], as: UTF8.self)
        let word = language.ignoresCase ? text.lowercased() : text
        if !isMember, language.keywords.contains(word) {
            return language.isShell && !startsCommand ? nil : .keyword
        }
        if !isMember, language.names.contains(word), namesSomething { return .keyword }
        if language.types.contains(word) { return .type }
        guard language.hasCapitalTypes, first >= 0x41, first <= 0x5A else {
            return isCall ? .function : nil
        }
        // MAX_SIZE is a constant, and T is a type.
        let isType = at - start == 1 || bytes[start..<at].contains { $0 >= 0x61 && $0 <= 0x7A }
        return isType ? .type : isCall ? .function : nil
    }

    // "for" is a word like any other in the arguments of a command.
    private var startsCommand: Bool {
        last == 0 || afterKeyword || ";|&(){!`".utf8.contains(last)
    }

    // "type" is a keyword in "type Name", and the name of something in "type: 1" and "type = 1".
    private var namesSomething: Bool {
        guard let next = next(after: at) else { return false }
        return next.isWord || "{\"'*@[".utf8.contains(next)
    }

    // MARK: - Heredocs

    // <<EOF, <<-EOF, <<~EOF and <<<EOF, with the name in quotes or not.
    private mutating func heredoc() -> Bool {
        guard let start = language.heredoc, heredocs != nil, has(start) else { return false }
        var name = at + start.count
        while name < bytes.count, "-~".utf8.contains(bytes[name]) { name += 1 }
        if start.count == 3 || language.isShell {
            while name < bytes.count, bytes[name] == UInt8(ascii: " ") { name += 1 }
        }
        if name < bytes.count, "'\"`".utf8.contains(bytes[name]) { name += 1 }
        let end = bytes[name...].firstIndex { !$0.isWord } ?? bytes.count
        guard end > name, !bytes[name].isDigit else { return false }
        // In Ruby, list <<item adds to the list.
        if language.hasRegex, bytes[name] < 0x41 || bytes[name] > 0x5A { return false }
        heredocs?.append(Array(bytes[name..<end]))
        at = end
        if at < bytes.count, "'\"`".utf8.contains(bytes[at]) { at += 1 }
        (last, afterKeyword) = (UInt8(ascii: "a"), false)
        return true
    }

    private mutating func readHeredocs() {
        for name in heredocs ?? [] {
            var line = at
            while true {
                guard line < bytes.count else {
                    // There's no end, so it wasn't one. The rest of the file isn't searched again.
                    heredocs = nil
                    return
                }
                let text = bytes[line...].firstIndex { !$0.isBlank } ?? bytes.count
                if has(name, at: text), !has(at: text + name.count, where: \.isWord) {
                    if line > at { marks.append(CodeMark(start: at, end: line, kind: .string)) }
                    at = text + name.count
                    break
                }
                line = lineEnd(line) + 1
            }
        }
        heredocs = []
        last = UInt8(ascii: "a")
    }

    // MARK: - Bytes

    private mutating func mark(_ start: Int, _ end: Int, _ kind: CodeKind) {
        marks.append(CodeMark(start: start, end: end, kind: kind))
        at = end
    }

    // Past the next start of code, for the HTML around PHP.
    private mutating func skip(to start: [UInt8]) {
        while at < bytes.count, !has(start) { at += 1 }
        at = min(at + start.count, bytes.count)
        while at < bytes.count, bytes[at].isWord || bytes[at] == UInt8(ascii: "=") { at += 1 }
        (last, afterKeyword) = (0, false)
    }

    private func next(after place: Int) -> UInt8? {
        bytes[min(place, bytes.count)...].first { !$0.isBlank }
    }

    private func lineEnd(_ place: Int) -> Int {
        bytes[min(place, bytes.count)...].firstIndex(of: .newline) ?? bytes.count
    }

    private func has(_ text: StaticString) -> Bool {
        text.withUTF8Buffer { has(Array($0)) }
    }

    private func has(_ text: [UInt8]) -> Bool { has(text, at: at) }

    private func has(_ text: [UInt8], at place: Int) -> Bool {
        guard place + text.count <= bytes.count else { return false }
        for index in text.indices where bytes[place + index] != text[index] { return false }
        return true
    }

    private func has(_ byte: UInt8, at place: Int) -> Bool { has(at: place) { $0 == byte } }

    private func has(at place: Int, where test: (UInt8) -> Bool) -> Bool {
        place < bytes.count && test(bytes[place])
    }
}

extension UInt8 {
    static let newline = UInt8(ascii: "\n")

    var isBlank: Bool { self == 0x20 || self == 0x09 || self == 0x0D }
    var isDigit: Bool { self >= 0x30 && self <= 0x39 }
    // A letter, a digit, "_", "$" or a part of a character that isn't ASCII.
    var isWord: Bool {
        isDigit || (self | 0x20 >= 0x61 && self | 0x20 <= 0x7A) || self == 0x5F || self == 0x24
            || self >= 0x80
    }
}
