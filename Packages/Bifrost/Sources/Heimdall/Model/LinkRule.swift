import BifrostFoundation
import BifrostModuleHostCore
import Foundation

// What a SourceLink opens: a web link a module gave, or a Slack message, whose link Heimdall
// builds itself from the workspace's own address, so a module can't add anything to it.
package enum SourceLinkTarget: Sendable, Equatable {
    case web(URL)
    case slack(channel: String, ts: String, thread: String?)

    // The target of a SourceLink's props as the shadow tree let them through: its href as a web
    // link, or its slack ref, and nil when it holds neither or both.
    package static func of(href: WireValue?, slack: WireValue?) -> SourceLinkTarget? {
        switch (href, slack) {
        case (.string(let text)?, nil): LinkRule.web(text).map(SourceLinkTarget.web)
        case (nil, let ref?): slackRef(ref)
        default: nil
        }
    }

    // A slack prop: an object of exactly channel and ts, and thread for a reply, each a Slack
    // id. A thread of null counts as none, as a message outside a thread has a null threadTs.
    package static func slackRef(_ value: WireValue) -> SourceLinkTarget? {
        guard case .object(let fields) = value,
            Set(fields.keys).isSubset(of: ["channel", "ts", "thread"]),
            case .string(let channel)? = fields["channel"], SlackIDs.isConversation(channel),
            case .string(let ts)? = fields["ts"], SlackIDs.isTimestamp(ts)
        else { return nil }
        switch fields["thread"] {
        case nil, .null?:
            return .slack(channel: channel, ts: ts, thread: nil)
        case .string(let thread)? where SlackIDs.isTimestamp(thread):
            return .slack(channel: channel, ts: ts, thread: thread)
        default:
            return nil
        }
    }
}

// What Heimdall does with a press of a web link: open it straight away, ask the user first with
// the whole URL in front of them, or refuse it.
package enum LinkDecision: Sendable, Equatable {
    case open, ask, refused
}

// Heimdall's link rule (user decisions 1 and 2, 2026-12-09). A web link is an https URL of 2,048
// UTF-16 units at most, with no user or password, no port but 443 and a host LinkHost takes,
// written only in the characters a URL can hold as it is, so nothing hidden, no space and no
// backslash, which browsers read as a slash. Then a link that holds a token of a known form, or
// any secret Bifrost holds, is refused, approved host or not, one to a host the module may open
// straight away opens, and any other asks.
//
// The secret check is a best effort. It reads the URL and its percent-decoded forms, up to three
// rounds of decoding, but a module that holds a secret can still reverse it, hex it or split it
// over two query values, and an approved host then gets it with no ask. So an approved host is
// trusted with anything in its URL, and a wildcard host with everything under it.
package enum LinkRule {
    // The longest a web link can be, in UTF-16 units.
    package static let maxUnits = 2_048

    private static let scheme = "https://"
    // How many rounds of percent-decoding the secret check reads.
    private static let decodings = 3

    // The URL when the text is a web link Heimdall can open, or nil.
    package static func web(_ text: String) -> URL? {
        guard (1...maxUnits).contains(text.utf16.count), text.utf8.allSatisfy(isURLByte),
            text.hasPrefix(scheme)
        else { return nil }
        let authority = text.dropFirst(scheme.count).prefix { !"/?#".contains($0) }
        guard !authority.contains("@") else { return nil }
        let host: Substring
        if let colon = authority.firstIndex(of: ":") {
            guard authority[authority.index(after: colon)...] == "443" else { return nil }
            host = authority[..<colon]
        } else {
            host = authority
        }
        // The parse has to agree with the text exactly, so what opens is what the module wrote
        // and what the user saw. encodedHost keeps an xn-- name as it's written, where the other
        // forms of the host turn it into the letters it stands for.
        guard LinkHost.isName(String(host)), let parts = URLComponents(string: text),
            parts.scheme == "https", parts.encodedHost == String(host),
            parts.percentEncodedUser == nil, parts.percentEncodedPassword == nil,
            parts.port == nil || parts.port == 443, let url = URL(string: text),
            url.absoluteString == text
        else { return nil }
        return url
    }

    // What a press of the link does. allowed is the hosts the module may open straight away, nil
    // when it doesn't hold open-links, where no host matches. The core never gets that far for a
    // module without open-links, as its web links are off. A URL web doesn't take is refused.
    package static func decide(_ url: URL, allowed: [String]?, secrets: [String]) -> LinkDecision {
        let text = url.absoluteString
        guard web(text) != nil, let name = host(of: url) else { return .refused }
        if holdsSecret(text, secrets: secrets) { return .refused }
        guard let allowed, allowed.contains(where: { LinkHost.matches(name, $0) }) else {
            return .ask
        }
        return .open
    }

    // The host of a web link, for the confirm and the Event log, with an xn-- name as it's
    // written, so a name that only looks like another can't pass for it.
    package static func host(of url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.encodedHost
    }

    // The link to a Slack message in the workspace at teamURL, built by Heimdall alone:
    // <team>archives/<channel>/p<ts without its dot>, and for a reply ?thread_ts=<thread>&cid=
    // <channel> after it. nil when the team URL isn't https under .slack.com, an id isn't Slack's
    // or the channel isn't one a module may read.
    package static func slackURL(teamURL: String, channel: String, ts: String, thread: String?)
        -> URL?
    {
        guard let team = SlackConnection.teamURL(teamURL), SlackEligibility.mayRead(channel),
            SlackIDs.isTimestamp(ts), thread.map(SlackIDs.isTimestamp) ?? true
        else { return nil }
        var text = "\(team)archives/\(channel)/p\(ts.filter { $0 != "." })"
        if let thread { text += "?thread_ts=\(thread)&cid=\(channel)" }
        return web(text)
    }

    // True when the mask finds a token of a known form, or one of the secrets, in the text or in
    // any of its first three percent-decoded forms, so a token written as %67hp_ or encoded
    // twice is found too.
    static func holdsSecret(_ text: String, secrets: [String]) -> Bool {
        var form = text
        for round in 0...decodings {
            if TokenMask.mask(form, secrets: secrets) != form { return true }
            guard round < decodings else { break }
            let decoded = percentDecoded(form)
            if decoded == form { break }
            form = decoded
        }
        return false
    }

    // The text with every %XX that's two hex digits made the byte it stands for, and anything
    // else left as it is, so a stray % can't stop the rest decoding. Bytes that aren't UTF-8
    // become U+FFFD, which the mask reads past.
    private static func percentDecoded(_ text: String) -> String {
        let bytes = Array(text.utf8)
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var index = 0
        while index < bytes.count {
            if bytes[index] == UInt8(ascii: "%"), index + 2 < bytes.count,
                let high = hexValue(bytes[index + 1]), let low = hexValue(bytes[index + 2])
            {
                out.append(high << 4 | low)
                index += 3
            } else {
                out.append(bytes[index])
                index += 1
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): byte - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): byte - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): byte - UInt8(ascii: "A") + 10
        default: nil
        }
    }

    // A byte a URL can hold as it is: ASCII letters and digits, - . _ ~, the delimiters
    // : / ? # @ ! $ & ' ( ) * + , ; = and the % of an escape. Square brackets only belong round
    // an IP address, which a link can't have, so they're refused with everything else.
    private static func isURLByte(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
            UInt8(ascii: "0")...UInt8(ascii: "9"):
            true
        default:
            "-._~:/?#@!$&'()*+,;=%".utf8.contains(byte)
        }
    }
}
