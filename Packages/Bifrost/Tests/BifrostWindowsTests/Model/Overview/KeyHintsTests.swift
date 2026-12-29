import BifrostSessions
import BifrostTestSupport
import Testing

@testable import BifrostKeyboard
@testable import BifrostWindows

// The keys at the bottom, for what's selected (docs/behaviour/overview.md, "The keys at the
// bottom").
@Suite("Key hints")
struct KeyHintsTests {
    private func texts(
        _ subject: KeyHints.Subject, next: Bool = false, _ keys: KeyMap = .defaults,
        hasKeyboard: Bool = true
    ) -> [String] {
        KeyHints.hints(subject, hasNextAlert: next, keys: keys, hasKeyboard: hasKeyboard).map {
            [$0.key, $0.text].compactMap(\.self).joined(separator: " ")
        }
    }

    @Test func theySayWhatTheKeysDo() {
        expectEqual(
            texts(.line(open: "Answer", mark: .dismiss), next: true),
            ["↵ Answer", "D Dismiss", "N Next alert"])
        expectEqual(
            texts(.line(open: "Open", mark: .markRead, canMessage: true)),
            ["↵ Open", "D Mark as read", "M Message"])
        expectEqual(
            texts(.line(open: "Open", mark: nil, canInterrupt: true)), ["↵ Open", "X Interrupt"])
        expectEqual(texts(.line(open: nil, mark: nil, canResume: true)), ["⌘R Resume"])
        expectEqual(texts(.heading), ["↵ Open"])
        expectEqual(texts(.empty), ["⌘N New session"])
        expectEqual(texts(.none), [])
        // D doesn't mark as unread, so it isn't there.
        expectEqual(texts(.line(open: "Open", mark: .markUnread)), ["↵ Open"])
        // Without the keyboard only the way back shows.
        expectEqual(
            texts(.line(open: "Open", mark: .dismiss), next: true, hasKeyboard: false),
            ["⌘0 Back to Overview"])
    }

    // A key that somebody turned Off has no hint, unless no other button does the same.
    @Test func aKeyThatIsOffHasNoHint() throws {
        let off = KeyMap([
            .dismiss: .off, try #require(KeySlot("open:key2")): .off,
            try #require(KeySlot("send-message:key")): .off,
        ])
        expectEqual(
            texts(.line(open: "Open", mark: .dismiss, canMessage: true), off),
            ["O Open", "Dismiss"])
    }
}
