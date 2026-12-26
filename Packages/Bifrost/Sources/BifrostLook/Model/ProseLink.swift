// Where a link in somebody's text really goes (docs/behaviour/review-window.md, "What's been
// written"). Anybody can write one, so only a plain web address opens, and words that claim another
// host get the real address behind them.
import BifrostFoundation
import Foundation

struct ProseLink {
    // Only one that may be opened.
    let url: URL?
    private let address: String

    init(_ address: String) {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = URL(string: address)
        let scheme = target?.scheme?.lowercased()
        // A name in front of the host is only there to look like one.
        let isOpen =
            (scheme == "https" || scheme == "http") && target?.host()?.isEmpty == false
            && target?.user() == nil && target?.password() == nil
        url = isOpen ? target : nil
        self.address = isOpen ? target?.absoluteString ?? address : address
    }

    // What stands behind its words, or nil when they say enough.
    func more(for words: String, _ told: inout Set<String>) -> String? {
        if let host = url?.host() {
            return Self.claims(words, anotherThan: host) ? Self.short(address) : nil
        }
        // Where it goes can't be opened from here, so that's in the text, once for each address.
        let isSaid = address.isEmpty || address.hasSuffix(words)
        return !isSaid && told.insert(address).inserted ? address : nil
    }

    // The host is what somebody looks for here, so all of that is always there.
    private static func short(_ address: String) -> String {
        let start = address.range(of: "://")?.upperBound ?? address.startIndex
        let host = address[start...].firstIndex { "/?#".contains($0) } ?? address.endIndex
        let most = address.index(address.startIndex, offsetBy: 120, limitedBy: address.endIndex)
        let end = max(host, most ?? address.endIndex)
        return address[..<end] + (end < address.endIndex ? "\u{2026}" : "")
    }

    // True when the words of a link are an address with another host than the one it opens.
    private static func claims(_ words: String, anotherThan host: String) -> Bool {
        func bare(_ host: some StringProtocol) -> String {
            let host = host.lowercased()
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
        return words.split(whereSeparator: \.isWhitespace).contains { typed in
            // Without what shows as nothing, or "github.com" with such a character isn't known.
            let seen = typed.unicodeScalars.filter { !TokenMask.isHidden($0) }
            let word = String(String.UnicodeScalarView(seen)).lowercased()
                .trimmingCharacters(in: .alphanumerics.inverted)
            let scheme = word.range(of: "://")
            let rest = scheme.map { word[$0.upperBound...] } ?? word[...]
            let own = rest.prefix { !"/?#:\\".contains($0) }
            guard !own.isEmpty, bare(own) != bare(host) else { return false }
            if scheme != nil || own.hasPrefix("www.") { return true }
            // "README.md" is a file, and "example.com" and "example.md/login" are addresses. There
            // are too many endings of hosts to know, so it's one unless it's known as a file's.
            guard own.contains(".") else { return false }
            if rest[own.endIndex...].first == "/" { return true }
            let ending = own.split(separator: ".").last ?? ""
            let isName = ending.count > 1 && ending.allSatisfy(\.isLetter)
            return (isName || ending.hasPrefix("xn--")) && !Self.files.contains(String(ending))
        }
    }

    // The endings of files that people write about. Some are a country's too, such as md.
    private static let files: Set<String> = [
        "md", "mdx", "txt", "log", "csv", "pdf", "json", "jsonc", "yaml", "yml", "toml", "xml",
        "plist", "lock", "ini", "cfg", "conf", "env", "html", "css", "scss", "js", "jsx", "mjs",
        "cjs", "ts", "tsx", "vue", "swift", "py", "rb", "rs", "go", "java", "kt", "kts", "gradle",
        "cs", "cpp", "hpp", "mm", "php", "sh", "sql", "tf", "png", "jpg", "jpeg", "gif", "svg",
        "webp",
    ]
}
