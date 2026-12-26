import BifrostFoundation
import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostDailyUpdate

// The text that the writer gets, and the shape of what it answers
// (docs/behaviour/daily-update.md, "What's sent").
@Suite("the text of the writer")
struct WriterInputTests {
    private func object(_ text: String) throws -> [String: JSONValue] {
        let start = try #require(text.range(of: "The input:\n")).upperBound
        return try #require(
            try JSONDecoder().decode(JSONValue.self, from: Data(text[start...].utf8)).object)
    }

    // A piece with everything on it that has to stay on this Mac.
    @Test func whatStaysOnThisMacIsNotInIt() throws {
        var own = piece("ticket:SHOP-118", yes: [.merged], no: [.released])
        own.keys += ["branch:/work/shop:renew-loans", "pr:example/shop#91"]
        own.links = [PieceLink(label: "PR #91", url: "https://github.com/example/shop/pull/91")]
        own.patches = ["0f1e2d3c"]
        own.merges = [PieceMerge(repo: "example/shop", commit: "abc1234def", at: wednesday(8, 0))]
        own.state = "Ready for test"
        own.facts.merged.source = "PR #91"
        let input = WriterInput(
            .draft, settings: settings(), areas: [areaOne], pieces: [own], isLonger: false)
        let text = input.text(rules: "The rules.")
        #expect(text.hasPrefix("The rules.\n\nThe input:\n{"))
        for secret in [
            "SHOP-118", "91", "github", "renew-loans", "example/shop", "0f1e2d3c", "abc1234def",
            "/work",
        ] {
            #expect(!text.contains(secret), "\(secret)")
        }
        let fields = try object(text)
        expectEqual(fields["words"], .int(60))
        let work = try #require(fields["work"]?.array?.first?.object)
        expectEqual(work["id"], "w1")
        expectEqual(work["state"], "Ready for test")
        expectEqual(
            work["facts"],
            .object([
                "implemented": "unknown", "pushed": "yes", "in_review": "unknown",
                "reviewed": "unknown", "merged": "yes", "released": "no",
                "confirmed": "unknown",
            ]))
    }

    // The description of how they write is enough by itself. Else the newest and the shortest go.
    @Test func aStyleOrTwoExamples() throws {
        var own = settings()
        own.allExamples = ["The first one, which is long enough.", "Nothing today.", "The newest."]
        func input(_ settings: DailySettings) -> WriterInput {
            WriterInput(.draft, settings: settings, areas: [areaOne], pieces: [], isLonger: true)
        }
        // The newest is the shortest as well, so the next newest goes with it.
        expectEqual(input(own).examples, ["Nothing today.", "The newest."])
        own.allExamples.append("One more, and it's the newest now.")
        expectEqual(input(own).examples, ["One more, and it's the newest now.", "The newest."])
        expectEqual(input(own).words, 120)
        own.style = "Short and friendly."
        let text = input(own).text(rules: "")
        #expect(input(own).examples.isEmpty)
        try expectEqual(object(text)["how_you_write"], "Short and friendly.")
        #expect(try object(text)["examples"] == nil)
    }

    @Test func longExamplesAreCutAtASentence() {
        let long = String(repeating: "This is a sentence of the newest one. ", count: 60)
        let short = String(repeating: "Short one. ", count: 20).trimmed()
        let picked = WriterInput.pick([short, long])
        #expect(picked.count == 2 && picked[1] == short)
        #expect(picked[0].hasSuffix("newest one."))
        #expect(picked.map(\.count).reduce(0, +) <= WriterInput.maxExamples)
        let link = "See [the board](https://example.com/x) now."
        expectEqual(WriterInput.pick([link]), ["See the board now."])
    }

    @Test func anAnswerHasEveryAreaAndHeadingOnce() throws {
        var own = settings()
        own.format.template = "**What's moved**\n\n**What's next**"
        let input = WriterInput(
            .draft, settings: own, areas: [areaOne],
            pieces: [piece("a"), piece("b", area: nil)], isLonger: false)
        let good = writerReply([[("I've added it — **today**.", ["w1"])], [("Nothing", [])]])
        let answer = try #require(WriterAnswer("```json\n\(good)\n```", input: input))
        expectEqual(answer.sentences["area-1"]?.map(\.text), ["I've added it - today.", "Nothing"])
        expectEqual(answer.sentences["area-1"]?.map(\.work), [["a"], []])
        expectEqual(answer.sentences["area-1"]?.map(\.heading), [0, 1])
        for bad in [
            "No JSON at all.", writerReply([[("One heading.", ["w1"])]]),
            writerReply([[("x", ["w9"])], [("Nothing", [])]]),
            writerReply([[("x", ["w1"])], [("Nothing", [])]], area: "area-7"),
        ] {
            #expect(WriterAnswer(bad, input: input) == nil, "\(bad)")
        }
    }
}
