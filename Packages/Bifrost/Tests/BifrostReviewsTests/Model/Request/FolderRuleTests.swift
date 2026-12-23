// Which folder a round may read on top of its own (docs/behaviour/reviews.md, "What a round can
// read").
import Testing

@testable import BifrostReviews

@Suite("the rule of a folder a round may read")
struct FolderRuleTests {
    static let home = "/Users/someone"

    // The home, a folder above it and the folders with the data of most apps are too much, and a
    // place with logins stays closed, whatever case it's typed in.
    @Test(arguments: [
        ("/Users/someone", FolderRule.Refusal.tooWide), ("/Users", .tooWide), ("/", .tooWide),
        ("/Volumes", .tooWide), ("/Users/someone/Library", .tooWide),
        ("/Users/someone/.config", .tooWide), ("/Users/Someone/library/Caches", .tooWide),
        ("/Users/someone/.ssh", .secret), ("/Users/someone/.SSH/keys", .secret),
        ("/Users/someone/.config/gh", .secret), ("/Users/someone/.cargo/credentials", .secret),
        ("/Users/someone/.bifrost/reviews", .secret), ("/Users/someone/a*", .pattern),
        ("/Users/someone/a[b]", .pattern),
    ])
    func aRefusedFolder(path: String, refusal: FolderRule.Refusal) {
        #expect(FolderRule.refusal(path, home: Self.home) == refusal)
    }

    @Test(arguments: [
        "/Users/someone/.nvm", "/Users/someone/.sshx", "/Users/someone/.cargo",
        "/Users/someone/tools/bin", "/Volumes/work/sdk", "/opt/tools",
    ])
    func anAllowedFolder(path: String) {
        #expect(FolderRule.refusal(path, home: Self.home) == nil)
    }

    // "~" is the home, and a path that doesn't say plainly where it goes is no path.
    @Test func theTypedPath() {
        #expect(FolderRule.path(" ~/.foo/ ", home: Self.home) == "/Users/someone/.foo")
        #expect(FolderRule.path("/opt//./a", home: Self.home) == "/opt/a")
        for text in ["", "foo", "~other/x", "/Users/someone/../x", "~/a\nb"] {
            #expect(FolderRule.path(text, home: Self.home) == nil, "\(text)")
        }
        #expect(FolderRule.shown("/Users/someone/.foo", home: Self.home) == "~/.foo")
        #expect(FolderRule.shown("/opt/a", home: Self.home) == "/opt/a")
    }
}
