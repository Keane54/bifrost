import BifrostModuleHostCore
import BifrostTestSupport
import Foundation
import Testing

@testable import Heimdall

// Heimdall's link rule: which texts are web links it can open, what a press of one does, and the
// links to Slack messages it builds itself. The tokens here are fakes shaped like real ones.

private func url(_ text: String) throws -> URL {
    try #require(LinkRule.web(text), "\(text)")
}

// A fake GitHub token: ghp_ and 36 letters and digits.
private let githubToken = "ghp_" + String(repeating: "a1B2", count: 9)
// A fake Slack user token behind its refresh prefix.
// The fake tokens are split so GitHub's secret scanning doesn't take them for real ones.
private let slackToken = "xoxe.xox" + "p-1-testabcdef0123456789"

@Suite("Link rule")
struct LinkRuleTests {
    // Every way a link could leave by the back door or hide what it is is refused: another
    // scheme, user info, an IP address, a local name, a port but 443, no host, a link over 2,048
    // units, a hidden or bidi character, a backslash (which browsers read as a slash), a tab or
    // a newline, an upper-case host, a trailing dot, a % that isn't an escape and a second #. One
    // https link with port 443, a query and a fragment is taken as it is, and so is one with
    // escapes.
    @Test func eachBadLinkIsRefused() throws {
        let long = "https://example.com/" + String(repeating: "a", count: 2_029)
        expectEqual(long.utf16.count, 2_049)
        let longest = String(long.dropLast())
        for bad in [
            "http://example.com/", "https://user:pw@example.com/",
            "https://example.com@evil.test/",
            "https://127.0.0.1/", "https://[::1]/", "https://localhost/", "https://printer.local/",
            "https://example.com:8443/", "javascript:alert(1)", "file:///etc/hosts",
            "https:///path", long, "https://example.com/a\u{202E}b",
            "https://example.com\\@evil.test/",
            "https://example.com/a\tb", "https://example.com/a\nb", "https://EXAMPLE.com/",
            "https://example.com./", "https://example.com:/", "https://example.com:0443/",
            "https://exa mple.com/", "HTTPS://example.com/", "https://example.com/\u{200B}", "",
            "https://xn--bcher-kva.example:443:443/", "https://example.com/a[b]",
            "https://example.com/a%zz", "https://example.com/a%2", "https://a.com/#b#",
        ] {
            #expect(LinkRule.web(bad) == nil, "\(bad)")
        }
        let taken = "https://example.com:443/a?b=c#d"
        try expectEqual(url(taken).absoluteString, taken)
        let escaped = "https://example.com/a%2Fb?q=%E2%9C%93#top"
        try expectEqual(url(escaped).absoluteString, escaped)
        try expectEqual(url(longest).absoluteString, longest)
        // An xn-- name is taken, and its host stays as it's written.
        let idna = try url("https://xn--bcher-kva.example/")
        expectEqual(LinkRule.host(of: idna), "xn--bcher-kva.example")
        expectEqual(LinkRule.maxUnits, 2_048)
    }

    // A link to a host the module may open opens straight away, a plain name only itself and a
    // wildcard every name under it.
    @Test func anAllowedHostOpensStraightAway() throws {
        let allowed = ["example.com", "*.example.org"]
        for text in [
            "https://example.com/a", "https://docs.example.org/b?c=d", "https://a.b.example.org/",
        ] {
            let decision = LinkRule.decide(try url(text), allowed: allowed, secrets: [])
            expectEqual(decision, .open, "\(text)")
        }
    }

    // Any other host asks, a wildcard's own domain and a look-alike included, and with no hosts
    // allowed every link asks. A module without open-links has its web links off, so the core
    // never asks for it, and the rule never opens one either.
    @Test func anyOtherHostAsks() throws {
        let allowed = ["example.com", "*.example.org"]
        for text in [
            "https://example.org/", "https://notexample.org/", "https://www.example.com/",
            "https://example.com.evil.test/", "https://other.test/",
        ] {
            let decision = LinkRule.decide(try url(text), allowed: allowed, secrets: [])
            expectEqual(decision, .ask, "\(text)")
        }
        let link = try url("https://example.com/")
        expectEqual(LinkRule.decide(link, allowed: [], secrets: []), .ask)
        expectEqual(LinkRule.decide(link, allowed: nil, secrets: []), .ask)
    }

    // A link holding a token of a known form, or one of Bifrost's own secrets, is refused even
    // to a host that opens straight away: in a query, percent-encoded once, twice or three times,
    // in the path, and a secret written out as it is. The check is a best effort (R18): four
    // rounds of encoding go past it, as the approval says.
    @Test func aLinkHoldingATokenIsRefused() throws {
        let allowed = ["example.com"]
        let own = "bifrost-own-secret-4815"
        let encoded = githubToken.replacing("_", with: "%5F")
        for text in [
            "https://example.com/?t=\(githubToken)", "https://example.com/?t=\(encoded)",
            "https://example.com/?t=\(githubToken.replacing("_", with: "%255F"))",
            "https://example.com/?t=\(githubToken.replacing("_", with: "%25255F"))",
            "https://example.com/%67hp%5F" + githubToken.dropFirst(4),
            "https://example.com/\(slackToken)/view", "https://example.com/#k=\(own)",
        ] {
            expectEqual(
                LinkRule.decide(try url(text), allowed: allowed, secrets: [own]), .refused,
                "\(text)")
        }
        // A token can sit in the host too, as a label of a host the module may open.
        let inHost = try url("https://xox" + "b-1234567890-abcdefghij.example.com/")
        expectEqual(LinkRule.decide(inHost, allowed: ["*.example.com"], secrets: []), .refused)
        let fourRounds = "https://example.com/?t=" + githubToken.replacing("_", with: "%2525255F")
        expectEqual(LinkRule.decide(try url(fourRounds), allowed: allowed, secrets: [own]), .open)
        // A stray % doesn't stop the rest decoding.
        #expect(LinkRule.holdsSecret("https://example.com/%zz?t=\(encoded)", secrets: []))
        // A secret too short to be one, and an ordinary link, open.
        let plain = try url("https://example.com/?page=2&q=bifrost")
        expectEqual(LinkRule.decide(plain, allowed: allowed, secrets: ["page", own]), .open)
    }

    // A link to a Slack message is built from the workspace's own address and the message's ids,
    // with the thread for a reply, and nothing else. A team URL that isn't https under .slack.com,
    // or an id that isn't Slack's, gives none.
    @Test func aSlackLinkIsBuiltByHeimdall() {
        let team = "https://example-team.slack.com/"
        let message = LinkRule.slackURL(
            teamURL: team, channel: "C0123ABCD", ts: "1733740000.000100", thread: nil)
        expectEqual(
            message?.absoluteString,
            "https://example-team.slack.com/archives/C0123ABCD/p1733740000000100")
        let reply = LinkRule.slackURL(
            teamURL: team, channel: "C0123ABCD", ts: "1733740100.000200",
            thread: "1733740000.000100")
        expectEqual(
            reply?.absoluteString,
            "https://example-team.slack.com/archives/C0123ABCD/p1733740100000200"
                + "?thread_ts=1733740000.000100&cid=C0123ABCD")
        for bad in [
            "http://example-team.slack.com/", "https://evilslack.com/",
            "https://x.slack.com.evil.test/", "https://example-team.slack.com:8443/",
            "https://someone@example-team.slack.com/", "https://slack.com/", "",
        ] {
            #expect(
                LinkRule.slackURL(teamURL: bad, channel: "C0123ABCD", ts: "1733740000.000100",
                    thread: nil) == nil, "\(bad)")
        }
        #expect(
            LinkRule.slackURL(teamURL: team, channel: "D0123ABCD", ts: "1733740000.000100",
                thread: nil) == nil)
        #expect(
            LinkRule.slackURL(teamURL: team, channel: "C0123ABCD", ts: "1733740000", thread: nil)
                == nil)
        #expect(
            LinkRule.slackURL(teamURL: team, channel: "C0123ABCD", ts: "1733740000.000100",
                thread: "x") == nil)
    }

    // A SourceLink's slack prop takes exactly channel and ts, and thread for a reply, which may
    // be null for a message outside a thread.
    @Test func aSlackRefTakesOnlyItsKeys() {
        let ref: [String: WireValue] = [
            "channel": .string("C0123ABCD"), "ts": .string("1733740000.000100"),
        ]
        expectEqual(
            SourceLinkTarget.slackRef(.object(ref)),
            .slack(channel: "C0123ABCD", ts: "1733740000.000100", thread: nil))
        expectEqual(
            SourceLinkTarget.slackRef(.object(ref.merging(["thread": .null]) { $1 })),
            .slack(channel: "C0123ABCD", ts: "1733740000.000100", thread: nil))
        expectEqual(
            SourceLinkTarget.slackRef(
                .object(ref.merging(["thread": .string("1733739000.000001")]) { $1 })),
            .slack(
                channel: "C0123ABCD", ts: "1733740000.000100", thread: "1733739000.000001"))
        for bad: [String: WireValue] in [
            ref.merging(["team": .string("T0123ABCD")]) { $1 }, ["channel": .string("C0123ABCD")],
            ref.merging(["channel": .string("general")]) { $1 },
            ref.merging(["ts": .number(1_733_740_000)]) { $1 },
            ref.merging(["thread": .string("soon")]) { $1 },
        ] {
            #expect(SourceLinkTarget.slackRef(.object(bad)) == nil, "\(bad)")
        }
        #expect(SourceLinkTarget.slackRef(.string("C0123ABCD")) == nil)
    }
}
