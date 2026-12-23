import BifrostFoundation
import Foundation

// The bold text of a draft. A draft is Markdown with **bold** parts, and the panel shows the bold
// parts bold. A bold part is **text** on one line, with one or more characters between the pairs.
// All other text, also a single *, is plain text. The draft comes from a Claude run, so the text
// is never read as anything but this one rule.
package enum DailyMarkup {
    // The draft with each bold part in a bold run and the stars removed.
    package static func attributed(_ markdown: String) -> AttributedString {
        var result = AttributedString()
        let lines = markdown.replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
        for (index, line) in lines.enumerated() {
            if index > 0 { result.append(AttributedString("\n")) }
            for part in parts(of: line) {
                var run = AttributedString(part.text)
                if part.bold { run.inlinePresentationIntent = .stronglyEmphasized }
                result.append(run)
            }
        }
        return result
    }

    // Standard Markdown for Copy: each bold run is **text** again. White space at the edge of a
    // bold run goes outside the stars, and a bold run never spans a line break.
    package static func markdown(_ text: AttributedString) -> String {
        var output = ""
        for run in text.runs {
            let piece = String(text[run.range].characters)
            guard run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true else {
                output += piece
                continue
            }
            for (index, line) in piece.components(separatedBy: "\n").enumerated() {
                if index > 0 { output += "\n" }
                let core = line.trimmed()
                guard !core.isEmpty, let start = line.range(of: core) else {
                    output += line
                    continue
                }
                output += line[..<start.lowerBound] + "**" + core + "**" + line[start.upperBound...]
            }
        }
        return output
    }

    // The same words as simple HTML: bold, paragraphs, line breaks, lists and web addresses. It has
    // no fonts or colours, so it takes the look of where it's pasted.
    package static func html(_ markdown: String) -> String {
        var blocks: [String] = []
        var lines: [String] = []
        var items: [String] = []
        func endBlock() {
            if !lines.isEmpty { blocks.append("<p>\(lines.joined(separator: "<br>"))</p>") }
            if !items.isEmpty {
                blocks.append("<ul>\(items.map { "<li>\($0)</li>" }.joined())</ul>")
            }
            (lines, items) = ([], [])
        }
        for line in markdown.replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n").map({ $0.trimmed() })
        {
            let isItem = line.hasPrefix("- ") || line.hasPrefix("\u{2022} ")
            if line.isEmpty || (isItem ? !lines.isEmpty : !items.isEmpty) { endBlock() }
            if isItem {
                items.append(inline(String(line.dropFirst(2))))
            } else if !line.isEmpty {
                lines.append(inline(line))
            }
        }
        endBlock()
        return "<meta charset=\"utf-8\">" + blocks.joined()
    }

    private static func inline(_ line: String) -> String {
        parts(of: line).map { part in
            var html = ""
            var rest = Substring(part.text)
            while let link = rest.firstMatch(of: /https?:\/\/\w[^\s<>"]*/) {
                let address = address(link.output)
                html += escaped(rest[..<link.range.lowerBound])
                html += "<a href=\"\(escaped(address))\">\(escaped(address))</a>"
                rest = rest[address.endIndex...]
            }
            html += escaped(rest)
            return part.bold ? "<b>\(html)</b>" : html
        }.joined()
    }

    // The full stop after an address isn't part of it, and neither is a bracket that was opened
    // before it. The one in "/a_(b)" is.
    private static func address(_ text: Substring) -> Substring {
        var text = text
        while let last = text.last {
            let opening: Character? = last == ")" ? "(" : last == "]" ? "[" : nil
            let isLoose = opening.map { opening in
                text.count(where: { $0 == last }) > text.count(where: { $0 == opening })
            }
            guard isLoose ?? ".,;:!?'*\u{2019}\u{201D}".contains(last) else { break }
            text.removeLast()
        }
        return text
    }

    private static func escaped(_ text: Substring) -> String {
        String(text).replacing("&", with: "&amp;").replacing("<", with: "&lt;")
            .replacing(">", with: "&gt;").replacing("\"", with: "&quot;")
    }

    private struct Part {
        var text: String
        var bold: Bool
    }

    // The plain and bold parts of one line. The first ** opens a bold part, and the next **
    // closes it. The bold part needs one character at least.
    private static func parts(of line: String) -> [Part] {
        var parts: [Part] = []
        var rest = Substring(line)
        while let open = rest.range(of: "**") {
            let afterOpen = rest[open.upperBound...]
            // The bold part has one character at least, so the close is searched after it.
            guard afterOpen.startIndex < afterOpen.endIndex,
                let close = afterOpen.range(
                    of: "**",
                    range: afterOpen.index(after: afterOpen.startIndex)..<afterOpen.endIndex)
            else { break }
            if open.lowerBound > rest.startIndex {
                parts.append(Part(text: String(rest[..<open.lowerBound]), bold: false))
            }
            parts.append(Part(text: String(afterOpen[..<close.lowerBound]), bold: true))
            rest = afterOpen[close.upperBound...]
        }
        if !rest.isEmpty { parts.append(Part(text: String(rest), bold: false)) }
        return parts
    }
}
