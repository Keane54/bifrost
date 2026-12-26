import BifrostTestSupport
import Testing

@testable import Heimdall

// The hosts open-links can name, and how a pattern covers a URL's host.

@Suite("Link hosts")
struct LinkHostTests {
    // Each pattern open-links can't name: a bare or too-wide wildcard, one label, a local name
    // (home.arpa and anything else under .arpa included), an IP address, anything not already
    // plain lower-case ASCII, a bad label, a last label with a digit, a name past 253 characters
    // and a label past 63. The rest are taken as written, a shared suffix such as *.co.uk too.
    @Test func eachBadHostIsRefused() {
        let long = (0..<64).map { _ in "a" }.joined()
        let labels = Array(repeating: "abcdefghi", count: 25).joined(separator: ".")
        let tooLong = labels + ".abcd"
        let refused = [
            "*", "*.com", "com", "localhost", "printer.local", "a.internal", "a.localhost",
            "*.localhost", "127.0.0.1", "[::1]", "Example.com", "exa mple.com", "-a.com", "a-.com",
            "a..com", "example.c0m", tooLong, "\(long).com", "", ".example.com", "example.com.",
            "*.*.example.com", "a.*.example.com", "https://example.com", "example.com/a",
            "example.com:443", "user@example.com", "ex\u{0301}ample.com", "exämple.com",
            "*example.com", " example.com", "home.arpa", "router.home.arpa", "*.home.arpa",
            "1.0.0.127.in-addr.arpa",
        ]
        expectEqual(tooLong.utf8.count, 254)
        for text in refused {
            #expect(LinkHost.parse(text) == nil, "\(text)")
        }
        let longest = labels + ".abc"
        expectEqual(longest.utf8.count, 253)
        let taken = [
            "example.com", "*.example.org", "xn--bcher-kva.example", "a-b.example.com",
            "123.example.com", "\(String(long.dropLast())).com", longest, "*.co.uk",
            "*.github.io", "arpa.example.com",
        ]
        for text in taken {
            expectEqual(LinkHost.parse(text), text, "\(text)")
        }
    }

    // A URL's host has no wildcard, but otherwise follows the same rule.
    @Test func aURLsHostTakesNoWildcard() {
        #expect(LinkHost.isName("example.com"))
        #expect(LinkHost.isName("a.b.slack.com"))
        #expect(!LinkHost.isName("*.example.com"))
        #expect(!LinkHost.isName("EXAMPLE.com"))
        #expect(!LinkHost.isName("localhost"))
        #expect(!LinkHost.isName("router.home.arpa"))
        #expect(!LinkHost.isName("10.0.0.1"))
        #expect(!LinkHost.isName("example.com."))
    }

    // A wildcard covers every name under its domain, on whole labels, and never the domain
    // itself. A plain name covers only itself. A host or a pattern that breaks the rules covers
    // nothing.
    @Test func aWildcardMatchesOnlyWholeLabels() {
        #expect(LinkHost.matches("a.slack.com", "*.slack.com"))
        #expect(LinkHost.matches("a.b.slack.com", "*.slack.com"))
        #expect(!LinkHost.matches("slack.com", "*.slack.com"))
        #expect(!LinkHost.matches("notslack.com", "*.slack.com"))
        #expect(!LinkHost.matches("slack.com.evil.test", "*.slack.com"))
        #expect(LinkHost.matches("example.com", "example.com"))
        #expect(!LinkHost.matches("a.example.com", "example.com"))
        #expect(!LinkHost.matches("example.com.evil.test", "example.com"))
        #expect(!LinkHost.matches("anexample.com", "example.com"))
        #expect(!LinkHost.matches("A.slack.com", "*.slack.com"))
        #expect(!LinkHost.matches("a.example.com", "*.com"))
        #expect(!LinkHost.matches("printer.local", "*.local"))
    }
}
