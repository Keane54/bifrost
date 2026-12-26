import BifrostFoundation
import BifrostSessions
import BifrostTestSupport
import Testing

@testable import Heimdall

// The name of a session Discuss starts. Every name here has to pass the same check a New session
// start makes.

private func passesTheSessionCheck(_ name: String) -> Bool {
    let checked = NewSessionSpec.check(
        cwd: "/tmp", name: name, model: .standard, permissionMode: nil, prompt: "",
        worktree: false)
    return (try? checked.get())?.name == name
}

@Suite("Discuss rules")
struct DiscussRulesTests {
    @Test func theSessionNameStartsWithTheModuleName() {
        let plain = DiscussRules.sessionName(module: "- Finder", prompt: "Look at this")
        expectEqual(plain, "Finder: Look at this")
        // Tabs, line breaks and runs of spaces become one space, and hidden characters go.
        let messy = DiscussRules.sessionName(
            module: "Finder", prompt: "  Look\tat\r\n\n  this\u{200B}\u{202E}\u{2028}")
        expectEqual(messy, "Finder: Look at this")
        // A long prompt is cut to the longest name a session can have, and a cut that lands on a
        // space drops it.
        let long = DiscussRules.sessionName(
            module: "Finder", prompt: String(repeating: "a", count: 200))
        expectEqual(long.count, NewSessionSpec.maxName)
        #expect(long.hasPrefix("Finder: aaa"))
        let spaced = DiscussRules.sessionName(
            module: "Finder", prompt: String(repeating: "abc ", count: 30))
        expectEqual(spaced, "Finder: " + String(String(repeating: "abc ", count: 14).dropLast()))
        for name in [plain, messy, long, spaced] {
            #expect(passesTheSessionCheck(name), "\(name)")
        }
    }

    @Test func aPromptIsCleanedAndABlankOneIsRefused() {
        let cleaned = DiscussRules.prompt("Look\u{202E} at\u{200B} this\r\n\tnow")
        expectEqual(cleaned, "Look at this\n\tnow")
        let blanks = [
            "", "   ", "\n\t\r", "\u{200B}\u{2060}\u{FEFF}", " \u{200D}\u{FE0F} ", "\u{3164}",
        ]
        for blank in blanks {
            #expect(DiscussRules.prompt(blank) == nil, "\(blank.unicodeScalars.map(\.value))")
        }
    }
}
