// The hosts a module's links can go to. A manifest's open-links names up to 10 patterns, each a
// domain name such as example.com, or "*." and a domain such as *.example.com, which covers every
// name under that domain but never the domain itself.
//
// A name is lower-case ASCII, as IDNA writes any other letter as an xn-- label, of 253
// characters at most, with two labels or more of 1 to 63 letters, digits and hyphens that don't
// start or end with a hyphen. Its last label is letters only, so an IP address can't pass for
// one, and localhost and anything under .local, .localhost, .internal or .arpa (home.arpa is the
// name for home networks) are refused, as those reach this Mac or the network it's on rather than
// the web. A wildcard needs two labels or more after it, so *.com can't cover a whole top-level
// domain. A shared suffix such as *.co.uk or *.github.io still passes, as the user decided the
// rule stops there, and the approval shows the pattern exactly as the module wrote it.
package enum LinkHost {
    // The most hosts open-links can name.
    package static let most = 10

    private static let longest = 253
    private static let longestLabel = 63
    private static let wildcard = "*."
    // Last labels that never name a host on the web.
    private static let local: Set<String> = ["local", "localhost", "internal", "arpa"]

    // The pattern exactly as the manifest wrote it, or nil. Nothing is lowered or tidied, so the
    // approval shows the very text the module named, and anything that isn't already in its plain
    // form is refused.
    package static func parse(_ text: String) -> String? {
        guard (1...longest).contains(text.utf8.count) else { return nil }
        let name = text.hasPrefix(wildcard) ? String(text.dropFirst(wildcard.count)) : text
        return isName(name) ? text : nil
    }

    // The same rule with no wildcard, for the host of a URL a module wants to open.
    package static func isName(_ host: String) -> Bool {
        guard (1...longest).contains(host.utf8.count) else { return false }
        let labels = host.utf8.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy(isLabel), let last = labels.last,
            last.allSatisfy(isLetter)
        else { return false }
        return !local.contains(String(decoding: last, as: UTF8.self))
    }

    // True when the host is one the pattern covers: a plain name only itself, and *.x a name of
    // more labels that ends in .x, so the match is always on whole labels. A host or a pattern
    // that doesn't pass the rules matches nothing.
    package static func matches(_ host: String, _ pattern: String) -> Bool {
        guard isName(host), parse(pattern) != nil else { return false }
        guard pattern.hasPrefix(wildcard) else { return host == pattern }
        return host.hasSuffix(pattern.dropFirst(wildcard.count - 1))
    }

    private static func isLabel(_ label: Substring.UTF8View) -> Bool {
        guard (1...longestLabel).contains(label.count), let first = label.first,
            let last = label.last, first != UInt8(ascii: "-"), last != UInt8(ascii: "-")
        else { return false }
        return label.allSatisfy { isLetter($0) || isDigit($0) || $0 == UInt8(ascii: "-") }
    }

    private static func isLetter(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
    }

    private static func isDigit(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
    }
}
