import BifrostTestSupport
import Testing

@testable import BifrostReviews

// The words that differ between a line and the one it became.
@Suite("changed words", .testTimeLimit)
struct ChangedWordsTests {
    private func words(_ old: String, _ new: String) -> (old: [String], new: [String]) {
        func cut(_ line: String, _ parts: [Range<Int>]) -> [String] {
            let units = Array(line.utf16)
            return parts.map { String(decoding: units[$0], as: UTF16.self) }
        }
        let parts = ChangedWords.between(old, new)
        return (cut(old, parts.old), cut(new, parts.new))
    }

    @Test func onlyTheWordsThatDiffer() {
        let one = words("let limit = maxRetries(3)", "let limit = maxAttempts(5)")
        #expect(one.old == ["maxRetries", "3"] && one.new == ["maxAttempts", "5"])
        let two = words("call(a)", "call(a, signal)")
        #expect(two.old.isEmpty && two.new == [", signal"])
    }

    // The places count UTF-16 units, as every place in a line does.
    @Test func anEmojiBeforeAWordDoesntShiftIt() {
        let parts = ChangedWords.between("say(\"👍🏽\", one)", "say(\"👍🏽\", two)")
        #expect(parts.old == [12..<15] && parts.new == [12..<15])
    }

    @Test func twoLinesWithLittleInCommonGetNone() {
        let parts = words("return cache.value(for: key)", "throw NotThere()")
        #expect(parts.old.isEmpty && parts.new.isEmpty)
        #expect(words("same", "same").new.isEmpty)
    }

    // A minified line would take minutes.
    @Test func aVeryLongLineGetsNone() {
        let long = String(repeating: "a b ", count: 200)
        #expect(words(long + "one", long + "two").new.isEmpty)
    }
}
