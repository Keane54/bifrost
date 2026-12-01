import Testing

@testable import BifrostModuleHostCore

// The nesting check runs on raw bytes before any decode, so it has to count the levels the way a
// decoder would see them, and it can't recurse itself.

private func bytes(_ text: String) -> [UInt8] {
    Array(text.utf8)
}

@Suite("JSON nesting")
struct JSONNestingTests {
    // Objects count the same as arrays, so a mix of the two is held to the same depth.
    @Test func sixteenLevelsPassAndSeventeenFail() {
        let arrays = String(repeating: "[", count: 16) + String(repeating: "]", count: 16)
        #expect(JSONNesting.isWithin(bytes(arrays), depth: 16))
        #expect(!JSONNesting.isWithin(bytes("[" + arrays + "]"), depth: 16))
        let mixed =
            String(repeating: #"{"a":["#, count: 8) + "1" + String(repeating: "]}", count: 8)
        #expect(JSONNesting.isWithin(bytes(mixed), depth: 16))
        #expect(!JSONNesting.isWithin(bytes("[" + mixed + "]"), depth: 16))
    }

    // An escaped quote doesn't end a string, and an escaped backslash doesn't escape the quote
    // after it, so the brackets that follow that string count again.
    @Test func bracketsInStringsDontCount() {
        #expect(JSONNesting.isWithin(bytes(#"{"a":"[[[[\"[[[["}"#), depth: 1))
        #expect(!JSONNesting.isWithin(bytes(#"{"a":"\\","b":[[1]]}"#), depth: 2))
    }

    // A close takes its level back, so a hundred empty arrays side by side are still two deep.
    @Test func siblingsDontAddUp() {
        let siblings = "[" + String(repeating: "[]", count: 100) + "]"
        #expect(JSONNesting.isWithin(bytes(siblings), depth: 2))
        #expect(!JSONNesting.isWithin(bytes(siblings), depth: 1))
    }

    @Test func aHundredThousandOpenBracketsFail() {
        let open = String(repeating: "[", count: 100_000)
        #expect(!JSONNesting.isWithin(bytes(open), depth: HostLimits.nesting))
    }

    // A close before its open can't buy extra levels later in the line.
    @Test func aCloseWithNothingOpenFails() {
        let line = "]" + String(repeating: "[", count: 17)
        #expect(!JSONNesting.isWithin(bytes(line), depth: 16))
        #expect(!JSONNesting.isWithin(bytes("[]]"), depth: 16))
    }
}
