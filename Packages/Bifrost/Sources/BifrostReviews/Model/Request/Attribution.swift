// AI credit in what Bifrost commits and posts for a PR session (docs/behaviour/reviews.md, "AI
// credit"). A session can't commit, push or post, so it writes its commit message or reply into
// its result and Bifrost runs git and gh with it. A co-author trailer or a "Generated with" line
// that the model adds out of habit would reach the PR that way, hooks or not, so Bifrost takes
// those lines out as it reads a result and again just before it commits, posts or writes, which
// also catches a text it stored before. With "Add an AI co-author line to commits" on, it then
// adds one trailer of its own to each commit.
import BifrostFoundation
import BifrostSessions

// How one AI provider's credit looks, and how Bifrost names its models in a trailer. The words
// are in lower case.
package struct AIProvider: Sendable {
    // The name of the provider's models in the trailer Bifrost writes, for example "Claude".
    package var name: String
    // The program that runs the agent, for a text that says where something goes or what to update.
    package var program: String
    // The address of the trailer Bifrost writes.
    package var address: String
    // A co-author trailer is the provider's when its address is at one of these domains...
    package var domains: [String]
    // ...or its name is a model's: the provider's name with one family and maybe a version
    // ("Claude Opus 4.5"), or one of the agents ("Claude Code"). The bare name ("Claude") only
    // counts with a noreply address or none, so a person called Claude keeps their line.
    package var families: [String]
    package var agents: [String]
    // The products a "Generated with" line names.
    package var products: [String]

    package static let anthropic = AIProvider(
        name: "Claude", program: "Claude Code", address: "noreply@anthropic.com",
        domains: ["anthropic.com"],
        families: ["opus", "sonnet", "haiku", "fable"], agents: ["claude code"],
        products: ["claude code", "claude"])
}

// The co-author of a commit: the model of the round, as the trailer Bifrost writes names it.
package struct CoAuthor: Sendable, Equatable {
    package var name: String
    package var address: String

    // The model's family after the provider's name, for example "Claude Opus", or the provider's
    // name alone for the standard model, since Bifrost can't tell which model that is.
    package init(_ model: ModelChoice, provider: AIProvider = Attribution.provider) {
        let family = model.rawValue.prefix(1).uppercased() + model.rawValue.dropFirst()
        name = family.isEmpty ? provider.name : provider.name + " " + family
        address = provider.address
    }

    package var trailer: String { "Co-Authored-By: \(name) <\(address)>" }
}

package enum Attribution {
    // The providers whose credit Bifrost takes out. Only the current one is in the list.
    package static let providers: [AIProvider] = [.anthropic]
    // The provider of the sessions now, whose models a trailer names.
    package static let provider = AIProvider.anthropic
    // The most that commitMessage adds to a message: a blank line and the longest trailer.
    package static let trailerRoom =
        ModelChoice.allCases.map { "\n\n\(CoAuthor($0).trailer)".utf16.count }.max() ?? 0

    // The text with every line of AI credit taken out (isCredit), then the blank lines that leaves
    // at the end, and the extra blank lines a taken line leaves between two paragraphs. A line
    // that's also in kept stays, so a ticket field keeps a line it had before the edit. A text
    // with no such line comes back byte for byte. A CRLF line keeps its "\r" (lines).
    package static func strip(_ text: String, keeping kept: String = "") -> String {
        var lines = Self.lines(text)
        let ended = lines.count > 1 && lines.last == ""
        if ended { lines.removeLast() }
        let keep = Set(Self.lines(kept).map { $0.trimmed() })
        var out: [String] = []
        var removed = false
        // True from a taken line at the start or after a blank one, until the next line with text.
        var gap = false
        for line in lines {
            if isCredit(line) && !keep.contains(line.trimmed()) {
                removed = true
                gap = gap || (out.last.map { isBlank($0) } ?? true)
                continue
            }
            if gap && isBlank(line) { continue }
            gap = false
            out.append(line)
        }
        guard removed else { return text }
        while let last = out.last, isBlank(last) { out.removeLast() }
        return out.joined(separator: "\n") + (ended && !out.isEmpty ? "\n" : "")
    }

    // The message Bifrost commits: the session's credit taken out, then, with a co-author, its
    // one trailer after a blank line. A message whose last paragraph is already a block of
    // trailers (a person's co-author line, for example) gets it at the end of that block, since
    // git and GitHub only read the last paragraph as trailers.
    package static func commitMessage(_ message: String, coAuthor: CoAuthor?) -> String {
        let clean = strip(message)
        guard let coAuthor else { return clean }
        var body = Substring(clean)
        while let last = body.last, last.isWhitespace { body.removeLast() }
        let lines = body.split(separator: "\n", omittingEmptySubsequences: false)
        let paragraph = lines.reversed().prefix { !isBlank($0) }
        let joins = paragraph.count < lines.count && paragraph.allSatisfy(isTrailer)
        return String(body) + (joins ? "\n" : "\n\n") + coAuthor.trailer
    }

    // True for a line of AI credit: a co-author trailer of a provider's model, in any case, or a
    // line that says the text was generated with one of its products, with or without an emoji
    // and a link.
    package static func isCredit(_ line: some StringProtocol) -> Bool {
        providers.contains { isCoAuthor(line, of: $0) || isGenerated(line, by: $0) }
    }

    // A co-author trailer of the provider (AIProvider): its address, its name as a model or an
    // agent, or its bare name with a noreply address or none.
    private static func isCoAuthor(_ line: some StringProtocol, of provider: AIProvider) -> Bool {
        let text = line.trimmed()
        guard let key = text.prefixMatch(of: /co-authored-by\s*:/.ignoresCase()) else {
            return false
        }
        let value = text[key.range.upperBound...].lowercased()
        let open = value.firstIndex(of: "<")
        let address = open.map { start in
            value[value.index(after: start)...].prefix { $0 != ">" }.trimmed()
        }
        if let address, let at = address.lastIndex(of: "@") {
            let domain = address[address.index(after: at)...]
            if provider.domains.contains(where: { domain == $0 || domain.hasSuffix("." + $0) }) {
                return true
            }
        }
        let name = open.map { value[..<$0] } ?? value[...]
        let words = name.split(whereSeparator: { $0.isWhitespace || $0 == "-" }).map(String.init)
        guard words.first == provider.name.lowercased() else { return false }
        if provider.agents.contains(words.joined(separator: " ")) { return true }
        let rest = words.dropFirst()
        guard !rest.isEmpty else { return address.map(isBotAddress) ?? true }
        return rest.count(where: { provider.families.contains($0) }) == 1
            && rest.allSatisfy { provider.families.contains($0) || isVersion($0) }
    }

    // The private addresses a code host gives each person, which hold "noreply" but are still
    // that person's, in lower case.
    private static let personalDomains = ["users.noreply.github.com"]

    // True for an empty address or a noreply one that isn't a person's private address.
    private static func isBotAddress(_ address: String) -> Bool {
        if address.isEmpty { return true }
        let domain = address.split(separator: "@").last.map(String.init) ?? ""
        if personalDomains.contains(domain) { return false }
        return address.contains("noreply") || address.contains("no-reply")
    }

    // A version of a model's name, for example "4.5" or "3".
    private static func isVersion(_ word: String) -> Bool {
        word.first?.isNumber == true && word.allSatisfy { $0.isNumber || $0 == "." }
    }

    // The line in lower-case words, with its links and every mark, emoji and bracket gone, has
    // to read "generated with <product>".
    private static func isGenerated(_ line: some StringProtocol, by provider: AIProvider) -> Bool {
        let text = String(line).replacing(/https?:\/\/\S*/.ignoresCase(), with: " ")
        let words = String(text.lowercased().map { $0.isLetter || $0.isNumber ? $0 : " " })
            .split(separator: " ").joined(separator: " ")
        return provider.products.contains { words == "generated with " + $0 }
    }

    // A git trailer: a token of letters, digits and "-", a colon and a value.
    private static func isTrailer(_ line: Substring) -> Bool {
        line.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9-]*:\s+\S.*/) != nil
    }

    private static func isBlank(_ line: some StringProtocol) -> Bool {
        line.allSatisfy(\.isWhitespace)
    }

    // The lines of a text, split at each "\n" scalar. A Character split never would at a CRLF,
    // since "\r\n" is one Character, so a line keeps its "\r" and joins back byte for byte.
    private static func lines(_ text: String) -> [String] {
        text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map {
            String(Substring($0))
        }
    }
}

extension TicketTexts {
    // The texts with the AI credit that the prepare job added to the new one taken out. A line
    // the field already holds stays, since the edit changes nothing else in it.
    package var withoutCredit: TicketTexts {
        TicketTexts(current: current, new: Attribution.strip(new, keeping: current))
    }
}
