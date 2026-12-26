import BifrostTestSupport
import Foundation
import Testing

@testable import BifrostDailyUpdate

// Which sentence the user is in (docs/behaviour/daily-update.md, "The evidence").
@Suite("the place in a draft")
struct DraftPlaceTests {
    private let work = AreaWork(sentences: [
        sentence("Renewals are in.", ["a"]), sentence("Reminders are up for review.", ["b"]),
        sentence("Nothing", heading: 1), sentence("Nothing", heading: 2, id: "next"),
    ])
    private let plain = """
        Todays update

        What's moved
        Renewals are in. My own words.

        What's blocked or at risk?
        Nothing

        What's next
        Nothing
        """

    private func place(_ words: String, last: Bool = false) throws -> DraftPlace? {
        let found = try #require(plain.ranges(of: words).last)
        let first = try #require(plain.ranges(of: words).first)
        let offset = plain.distance(
            from: plain.startIndex, to: (last ? found : first).lowerBound)
        return DraftPlace.at(offset + 1, in: plain, work, headings: threeHeadings.headings)
    }

    @Test func aSentenceOfBifrostsAndOneOfTheUsers() throws {
        try expectEqual(
            place("Renewals"),
            DraftPlace(heading: 0, sentences: [work.sentences[0]], isChanged: false))
        // The one that isn't there as it was written is what the user's words came from.
        try expectEqual(
            place("My own"),
            DraftPlace(heading: 0, sentences: [work.sentences[1]], isChanged: true))
        try expectEqual(place("Nothing", last: true)?.sentences.map(\.id), ["next"])
        #expect(try place("What's moved") == nil && place("Todays") == nil)
    }
}
