import BifrostFoundation
import Foundation

// What Bifrost takes out of a title, a commit's subject or a description before the writer gets it
// (docs/behaviour/daily-update.md, "What's sent"): secrets, links, addresses, @names, ticket and
// pull request numbers, commit IDs, file names and code in backticks. It only finds what it
// recognises, so nobody's told that none of it is ever sent. A title reads a bit oddly without them
// now and then ("Fix a file"), and the user sees the same text under "See what's sent".
package enum Scrub {
    package static let maxTitle = 200
    package static let maxWhy = 500
    // The title of a change that had nothing else in it.
    static let nothing = "A change"

    // A title or a subject on one line. names are the branches and repositories of the piece.
    package static func title(_ text: String, names: [String] = []) -> String {
        var text = String(text.prefix(1000))
        // feat(cart)!: is for the history and not for a reader.
        if let match = text.prefixMatch(of: /\s*[a-z]+(\([^)]*\))?!?:\s+/) {
            text = String(text[match.range.upperBound...])
        }
        let clean = cut(line(text, names: names), to: maxTitle)
        guard let first = clean.first else { return nothing }
        return first.uppercased() + clean.dropFirst()
    }

    // One line of text, or nil when there's nothing left of it.
    package static func note(_ text: String?, max: Int = maxWhy, names: [String] = []) -> String? {
        guard let text else { return nil }
        let clean = cut(line(String(text.prefix(4000)), names: names), to: max)
        return clean.isEmpty ? nil : clean
    }

    // Why a pull request exists, from its description: the part under a heading such as Why or
    // Summary, else the first paragraph. A checklist, code, a table or a comment is never in it.
    package static func why(_ body: String, names: [String] = []) -> String? {
        var text = String(body.prefix(20_000)).replacing("\r\n", with: "\n")
        text = text.replacing(/<!--.*?(-->|$)/.dotMatchesNewlines(), with: "")
        text = text.replacing(/(```|~~~).*?(\1|$)/.dotMatchesNewlines(), with: "")
        var parts: [(heading: String, text: String)] = [("", "")]
        var isAfterBlank = true
        var isInList = false
        var isCode = false
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw).trimmed()
            // Code that's only indented. In a list, an indented line goes on with the item.
            let isIndented = raw.hasPrefix("    ") || raw.hasPrefix("\t")
            if line.isEmpty {
                isAfterBlank = true
            } else {
                let isItem = line.prefixMatch(of: /(?:[-*+]|[0-9]+[.)])\s/) != nil
                isCode = isIndented && !isItem && !isInList && (isCode || isAfterBlank)
                if isCode { continue }
                isInList = isItem || isInList && (isIndented || !isAfterBlank)
                isAfterBlank = false
            }
            if let heading = heading(line) {
                parts.append((heading, ""))
            } else if isProse(line) {
                parts[parts.count - 1].text += line + "\n"
            }
        }
        let filled = parts.compactMap { part -> (heading: String, text: String)? in
            let first = part.text.trimmed().components(separatedBy: "\n\n").first { !$0.isEmpty }
            return first.map { (part.heading, $0) }
        }
        let named = whyHeadings.lazy.compactMap { word in
            filled.first { $0.heading.hasPrefix(word) }
        }.first
        let best =
            named ?? filled.first { part in !otherHeadings.contains { part.heading.contains($0) } }
        return note(best?.text, names: names)
    }

    private static let whyHeadings = [
        "why", "motivation", "problem", "background", "context", "summary", "overview",
        "description", "what",
    ]
    private static let otherHeadings = [
        "test", "check", "screenshot", "note", "review", "how to", "rollout", "deploy", "todo",
    ]

    // The words of a heading in small letters: "## Why?" and "**Why**".
    private static func heading(_ line: String) -> String? {
        let match =
            line.wholeMatch(of: /#{1,6}\s+(.+?)#*/)?.output.1
            ?? line.wholeMatch(of: /\*\*([^*]+)\*\*:?/)?.output.1
        return match.map { $0.lowercased().filter { $0.isLetter || $0 == " " }.trimmed() }
    }

    private static func isProse(_ line: String) -> Bool {
        if line.hasPrefix("|") || line.hasPrefix("![") || line.hasPrefix("<") { return false }
        if line.prefixMatch(of: /[-*+]\s+\[[ xX]\]/) != nil { return false }
        return line.prefixMatch(
            of: /(co-authored-by|signed-off-by|🤖|generated with)/.ignoresCase()) == nil
    }

    // The products whose name ends like a file.
    private static let products: Set = [
        "node.js", "next.js", "nuxt.js", "vue.js", "react.js", "express.js", "three.js", "d3.js",
        "chart.js", "ember.js", "backbone.js",
    ]
    private static let fileEndings: Set = [
        "swift", "ts", "tsx", "js", "jsx", "mjs", "cjs", "py", "rb", "go", "rs", "java", "kt",
        "kts", "c", "h", "cc", "cpp", "hpp", "cs", "m", "mm", "php", "sh", "zsh", "sql", "json",
        "yml", "yaml", "toml", "md", "mdx", "css", "scss", "html", "vue", "svelte", "lock",
        "plist", "xcodeproj", "pbxproj", "tf", "gradle", "xml", "env", "ini", "cfg", "csv", "txt",
        "snap",
    ]

    // True when a word in the text is the name of a file.
    static func hasFile(_ text: String) -> Bool {
        text.matches(of: /[A-Za-z0-9_\-]+\.([A-Za-z]+)\b/).contains { match in
            fileEndings.contains(match.output.1.lowercased())
                && !products.contains(match.output.0.lowercased())
        }
    }

    private static func line(_ text: String, names: [String]) -> String {
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        var text = TokenMask.mask(withoutHiddenCharacters(flat), secrets: [])
        text = text.replacing(/!?\[([^\]]*)\]\([^)]*\)/) { $0.output.1 }
        text = text.replacing(/(https?:\/\/|www\.)[^\s)>\]]+/.ignoresCase(), with: "")
        text = text.replacing(/[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}/, with: "somebody")
        text = take(names, outOf: text)
        text = text.replacing(/`([^`]+)`/) { quoted(String($0.output.1)) }
        text = text.replacing(/(^|[\s(])@[A-Za-z0-9][A-Za-z0-9_\/\-]*/) {
            "\($0.output.1)somebody"
        }
        text = text.replacing(/[A-Za-z0-9_.\-]*\/[A-Za-z0-9_.\/\-]*\.[A-Za-z][A-Za-z0-9]*/) { _ in
            "a file"
        }
        text = text.replacing(/\.?[A-Za-z0-9_\-]+(\.[A-Za-z0-9_\-]+)*\.([A-Za-z]+)\b/) { match in
            let word = String(match.output.0)
            let isFile =
                fileEndings.contains(match.output.2.lowercased())
                && !products.contains(word.lowercased())
            return isFile ? "a file" : word
        }
        text = text.replacing(/([A-Za-z0-9_.\-]+\/[A-Za-z0-9_.\-]+)?#[0-9]+/, with: "")
        text = text.replacing(/\b(PR|pull request|MR|issue|ticket)\s+[0-9]+\b/.ignoresCase()) {
            "the \($0.output.1)"
        }
        text = text.replacing(/\b[A-Z][A-Z0-9]+-[0-9]+\b/.wordBoundaryKind(.simple)) { match in
            TicketNames.isTicket(String(match.output)) ? "" : String(match.output)
        }
        text = text.replacing(/\b[0-9a-f]{7,40}\b/) { match in
            let id = match.output
            let isHash = id.contains(where: \.isNumber) && id.contains(where: \.isLetter)
            return isHash ? "" : String(id)
        }
        // What the numbers leave behind: empty brackets, and a colon or a dash at an end.
        return tidy(text.replacing("`", with: "").replacing("**", with: ""))
    }

    // A text that's clean already, without the names either. The board and a milestone don't know
    // which repository their words are about.
    static func without(_ names: [String], _ text: String) -> String {
        let clean = take(names, outOf: text)
        return clean == text ? text : tidy(clean)
    }

    // The longest first, so a name inside another one doesn't leave half of it. A plain word such
    // as "pay" stays, as it's a word of the title as well.
    private static func take(_ names: [String], outOf text: String) -> String {
        // Most names aren't in a title, and there can be thousands of them, so only the ones that
        // are get sorted.
        let found = names.filter { name in
            name.contains { "/-_".contains($0) }
                && text.range(of: name, options: .caseInsensitive) != nil
        }
        var text = text
        for name in found.sorted(by: { $0.count > $1.count }) {
            var start = text.startIndex
            while let range = text.range(
                of: name, options: .caseInsensitive, range: start..<text.endIndex)
            {
                let before = text[..<range.lowerBound].last
                let after = text[range.upperBound...].first
                // "my-shops" isn't "my-shop".
                if [before, after].contains(where: { $0?.isLetter == true || $0?.isNumber == true })
                {
                    start = range.upperBound
                    continue
                }
                let place = text.distance(from: text.startIndex, to: range.lowerBound)
                text.removeSubrange(range)
                start = text.index(text.startIndex, offsetBy: place)
            }
        }
        return text
    }

    // What was between backticks. A plain word stays, a file is a file, and what looks like code
    // goes. A product and a version have a dot as well.
    private static func quoted(_ text: String) -> String {
        guard text.contains(where: { "(){}[]<>=;./\\_".contains($0) }),
            !products.contains(text.lowercased()), text.wholeMatch(of: /v?[0-9][0-9.]*/) == nil
        else { return text }
        let isName = text.wholeMatch(of: /[A-Za-z0-9_.\-\/]+/) != nil
        return isName && hasFile(text) ? "a file" : "some code"
    }

    private static func tidy(_ text: String) -> String {
        var text = text.replacing(/[(\[]\s*[,;]?\s*[)\]]/, with: "")
        text = text.replacing(/\s+([.,;:!?])/) { String($0.output.1) }
        text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return text.replacing(/^[\s:;,.–—\-]+/, with: "").replacing(/[\s:;,–—\-]+$/, with: "")
    }

    // At a sentence when one ends late enough, else at a word.
    private static func cut(_ text: String, to max: Int) -> String {
        guard text.count > max else { return text }
        let head = text.prefix(max)
        if let end = head.lastIndex(where: { ".!?".contains($0) }),
            head.distance(from: head.startIndex, to: end) > max / 2
        {
            return String(head[...end])
        }
        let word = head.lastIndex(of: " ").map { head[..<$0] } ?? head
        return String(word).trimmed() + "…"
    }
}
