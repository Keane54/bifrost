import BifrostFoundation
import Foundation

// A GitHub repository a module installs from, as owner and name. The only way to make one is
// parse, which takes what the user typed, so every repo Bifrost holds has an owner and a name
// that are safe to put in an API path. The JSON form is the owner/name path, and the decode runs
// it through parse too, so a hand-edited installed.json can't steer a request anywhere else.
package struct GitHubRepo: Codable, Sendable, Hashable {
    package let owner: String
    package let name: String

    private static let ownerLength = 1...39
    private static let nameLength = 1...100
    // What can come before owner/name.
    private static let prefixes = ["https://github.com/", "github.com/"]

    private init(owner: String, name: String) {
        self.owner = owner
        self.name = name
    }

    // owner/name, which the API paths use.
    package var path: String { "\(owner)/\(name)" }

    // How Bifrost shows the repo, as the source of an installed module.
    package var shown: String { "github.com/\(path)" }

    // Takes owner/name, github.com/owner/name or https://github.com/owner/name, with white space
    // around it, an optional trailing slash and then an optional .git, so a clone link pasted
    // with a slash on the end still names the repo rather than one called name.git. The owner is
    // 1 to 39 ASCII letters, digits, hyphens and underscores, which the accounts a company manages
    // have, not starting with a hyphen, and the name is 1 to 100 ASCII letters, digits, ".", "-"
    // and "_", but not "." or "..". Anything else, a query or another host among them, isn't a
    // repo. Every check is on bytes, so a character from
    // outside ASCII never passes.
    package static func parse(_ input: String) -> GitHubRepo? {
        var text = Substring(input.trimmed())
        if let prefix = prefixes.first(where: { text.hasPrefix($0) }) {
            text = text.dropFirst(prefix.count)
        }
        if text.hasSuffix("/") { text = text.dropLast() }
        if text.hasSuffix(".git") { text = text.dropLast(4) }
        let parts = text.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, isOwner(parts[0]), isName(parts[1]) else { return nil }
        return GitHubRepo(owner: String(parts[0]), name: String(parts[1]))
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let repo = Self.parse(try container.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(
                in: container, debugDescription: "Not a GitHub repository.")
        }
        self = repo
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(path)
    }

    private static func isOwner(_ text: Substring) -> Bool {
        guard ownerLength.contains(text.utf8.count), text.utf8.first != UInt8(ascii: "-") else {
            return false
        }
        return text.utf8.allSatisfy {
            isLetterOrDigit($0) || $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: "_")
        }
    }

    private static func isName(_ text: Substring) -> Bool {
        guard nameLength.contains(text.utf8.count), text != ".", text != ".." else {
            return false
        }
        return text.utf8.allSatisfy {
            isLetterOrDigit($0) || $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: ".")
                || $0 == UInt8(ascii: "_")
        }
    }

    private static func isLetterOrDigit(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
            || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
            || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
    }
}
