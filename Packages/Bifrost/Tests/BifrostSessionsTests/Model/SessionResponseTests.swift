import BifrostFoundation
import BifrostTestSupport
import Testing

@testable import BifrostSessions

// What's kept of a response: the start of a long one, and the question it ends on.
@Suite("the last response")
struct SessionResponseTests {
    private func response(_ start: String, end: String? = nil) throws -> SessionResponse {
        try #require(SessionResponse(start, end: end))
    }

    // A response as the mod sends it: the first 4,000 characters, and the end when that isn't all.
    private func sent(_ text: String) throws -> SessionResponse {
        try response(
            String(text.prefix(4000)), end: text.count > 4000 ? String(text.suffix(2000)) : nil)
    }

    @Test func aResponseThatFitsStaysAsItIs() throws {
        let text = "## Done\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n```\ncode\n```"
        let kept = try response(text)
        #expect(kept.text == text && !kept.isCut)
        #expect(SessionResponse(nil, end: nil) == nil && SessionResponse(" \n", end: nil) == nil)
    }

    @Test func aLongOneKeepsItsStartUpToALine() throws {
        let line = String(repeating: "word ", count: 19) + "end"
        let kept = try sent(Array(repeating: line, count: 60).joined(separator: "\n"))
        #expect(kept.isCut && kept.text.count <= 4000 && kept.text.count > 3800)
        #expect(kept.text.split(separator: "\n").allSatisfy { $0 == line })
    }

    @Test func oneLongLineIsCutBetweenTwoWords() throws {
        let kept = try sent("# Title\n" + String(repeating: "word ", count: 1000))
        #expect(kept.isCut && kept.text.hasSuffix("word…") && kept.text.count > 3900)
        // One word of that length has nowhere to be cut.
        #expect(try sent(String(repeating: "x", count: 5000)).text.count == 4001)
    }

    @Test(arguments: [("```swift", "```"), ("~~~~", "~~~~"), ("  ```", "  ```")])
    func aBlockOfCodeThatsCutIsClosed(open: String, close: String) throws {
        let code = Array(repeating: "let total = 1", count: 400).joined(separator: "\n")
        let text = try sent("Before.\n\n\(open)\n\(code)\n\(close)\n\nAfter.").text
        #expect(text.hasSuffix("let total = 1\n\(close)"))
    }

    // One that has only just started has nothing to show, and one that ended before it stays.
    @Test func aBlockOfCodeWithNothingInItGoes() throws {
        let text = String(repeating: "word\n", count: 797)
        let started = text + "```ts\n" + String(repeating: "x", count: 400)
        #expect(try sent(started).text.hasSuffix("word"))
        let ended = "```\na\n```\n" + String(repeating: "word\n", count: 1000)
        #expect(try sent(ended).text.hasSuffix("word"))
    }

    // Half a token has no form any more that says what it is.
    @Test func aTokenAtTheCutGoes() throws {
        let start = String(repeating: "word ", count: 797)
        let token = "ghp_" + String(repeating: "a1B2", count: 9)
        let kept = try sent(start + token + String(repeating: " more", count: 100))
        #expect(!kept.text.contains("ghp_") && !kept.beforeQuestion.contains("ghp_"))
        #expect(try !response("It's \(token).").text.contains("a1B2"))
    }

    // MARK: - The question

    @Test func theQuestionIsTheLastParagraphThatAsks() throws {
        let kept = try response("It's done.\n\nWhich one?\n\n1. This\n\n2. That")
        expectEqual(kept.question, "Which one?\n\n1. This\n\n2. That")
        expectEqual(kept.beforeQuestion, "It's done.")
        // An offer has no question mark.
        let offer = try response("It's done.\n\nSay so if the old check can go.")
        expectEqual(offer.question, "Say so if the old check can go.")
        let all = try response("Shall I go on?")
        #expect(all.question == "Shall I go on?" && all.beforeQuestion.isEmpty)
        // An empty line in a block of code doesn't end the paragraph.
        let code = try response("It's done.\n\nRun it?\n```\na?\n\nb\n```")
        expectEqual(code.beforeQuestion, "It's done.")
    }

    // Every word is in one of the two, whatever the length.
    @Test func aLongParagraphIsSharedBetweenTheTwo() throws {
        let kept = try response(String(repeating: "word ", count: 400) + "Which one?")
        #expect(kept.question.hasSuffix("Which one?") && kept.question.count <= 501)
        #expect(kept.beforeQuestion.hasSuffix("word…"))
        expectEqual(kept.question.count + kept.beforeQuestion.count, 2010 + 1)
    }

    @Test func theQuestionOfALongResponseIsAtItsEnd() throws {
        let line = String(repeating: "word ", count: 19) + "end"
        let start = Array(repeating: line, count: 60).joined(separator: "\n")
        let kept = try sent(start + "\n\nShall I go on?")
        expectEqual(kept.question, "Shall I go on?")
        expectEqual(kept.beforeQuestion, kept.text)
        // The first 4,000 characters end in the middle of this one.
        let near = String(repeating: "word\n", count: 790)
        let question = "Which one?\n1. " + String(repeating: "a", count: 200) + "\n2. This"
        let cut = try sent(near + "\n" + question)
        expectEqual(cut.question, question)
        #expect(cut.isCut && cut.beforeQuestion.hasSuffix("word"))
    }
}
