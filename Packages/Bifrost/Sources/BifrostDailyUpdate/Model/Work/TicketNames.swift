import Foundation

// The ticket IDs in a title, a description or a branch name, such as SHOP-142.
package enum TicketNames {
    // They look like the start of a ticket ID and never are.
    private static let others: Set = [
        "UTF", "SHA", "ISO", "RFC", "HTTP", "TLS", "SSL", "MD", "AES", "RSA", "CVE", "ES", "UTC",
        "GMT", "ARM", "PR", "FIX", "FEAT", "FEATURE", "BUG", "BUGFIX", "HOTFIX", "CHORE", "TEST",
        "DOCS", "REFACTOR", "RELEASE", "STEP", "PART", "PHASE", "ISSUE", "TASK", "WIP", "TOP",
        "LAST", "MAX", "MIN", "NODE", "PYTHON", "SWIFT", "IOS", "MACOS",
    ]

    package static func isTicket(_ id: String) -> Bool {
        guard let prefix = id.split(separator: "-").first.map(String.init) else { return false }
        // V2-3 and H264-5 are versions and not tickets.
        return !others.contains(prefix) && prefix.wholeMatch(of: /[VHPX][0-9]+/) == nil
    }

    // In the order of the text, each once.
    package static func find(in text: String) -> [String] {
        unique(
            text.matches(of: /\b[A-Z][A-Z0-9]+-[0-9]+\b/.wordBoundaryKind(.simple))
                .map { String($0.output) })
    }

    // A branch often has its ticket in small letters, at the start of a part: pay/shop-142-retry.
    package static func find(inBranch name: String) -> [String] {
        let parts = name.split(separator: "/").compactMap { part in
            part.uppercased().prefixMatch(of: /[A-Z][A-Z0-9]+-[0-9]+(?![A-Z0-9])/)
                .map { String($0.output) }
        }
        return unique(find(in: name) + parts)
    }

    private static func unique(_ ids: [String]) -> [String] {
        var seen = Set<String>()
        return ids.filter { isTicket($0) && seen.insert($0).inserted }
    }
}
