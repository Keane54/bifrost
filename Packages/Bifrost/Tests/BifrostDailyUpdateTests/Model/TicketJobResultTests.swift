import BifrostFoundation
import Foundation
import Testing

@testable import BifrostDailyUpdate

// The results of the two ticket jobs (docs/behaviour/reviews.md, "Ticket edits"). The board's
// text is text Bifrost doesn't trust, so the check is strict and one broken rule fails the job.

// The JSON output of claude -p whose final reply ends with the text between the ticket markers.
func ticketOutput(_ text: String, isError: Bool = false) -> Data {
    reply(
        "I read the ticket.\n\(TicketJobResult.begin)\n\(text)\n\(TicketJobResult.end)",
        isError: isError)
}

private func prepared(_ text: String) -> Result<BoardTexts, TicketJobFailure> {
    TicketJobResult.prepared(ticketOutput(text))
}

private func applied(_ text: String) -> Result<BoardWrite, TicketJobFailure> {
    TicketJobResult.applied(ticketOutput(text))
}

// The JSON object {"current", "new"} of these texts.
private func texts(_ current: String, _ new: String) -> String {
    let value: JSONValue = ["current": .string(current), "new": .string(new)]
    return String(decoding: (try? JSONEncoder().encode(value)) ?? Data(), as: UTF8.self)
}

@Suite("the results of the ticket jobs")
struct TicketJobResultTests {
    @Test func aGoodPrepareGivesTheTwoTexts() {
        let current = "Given a PR\n- it runs the checks"
        let new = "Given a PR (except Dependabot PRs)\n\t- it runs the checks"
        #expect(prepared(texts(current, new)) == .success(BoardTexts(current: current, new: new)))
        // An empty field can get its first text.
        let first = BoardTexts(current: "", new: "Given a PR")
        #expect(prepared(texts("", "Given a PR")) == .success(first))
        // Each text can have 10,000 UTF-16 units, as a stored ticket edit can.
        // A joiner inside an emoji sequence is fine.
        let family = "Owners: 👨\u{200D}👩\u{200D}👧"
        #expect(prepared(texts("a", family)) == .success(BoardTexts(current: "a", new: family)))
        let long = String(repeating: "a", count: 10_000)
        #expect(prepared(texts(long, "b")) == .success(BoardTexts(current: long, new: "b")))
        #expect(prepared(texts("a", long)) == .success(BoardTexts(current: "a", new: long)))
    }

    @Test func aPrepareWithNoChangeIsBad() {
        #expect(prepared(texts("Same text", "Same text")) == .failure(.badResult))
        let bad = [
            texts("a", ""),
            texts("a", "b\rc"),
            // The same text with another kind of line break is no change.
            texts("a\r\nb", "a\nb"),
            texts("a", "b\u{7}"),
            texts("a\u{1B}[31m", "b"),
            texts("a", "b\u{85}"),
            // A bidi override or isolate could make the card read differently from the write.
            texts("a", "b\u{202E}c"),
            texts("a\u{202A}", "b"),
            texts("a", "b\u{2066}c\u{2069}"),
            texts("a", "b\u{2068}"),
            #"{"current":"a","new":"b","note":"x"}"#,
            #"{"current":"a"}"#,
            #"{"current":1,"new":"b"}"#,
            #"["a","b"]"#,
            "not JSON",
        ]
        for text in bad {
            #expect(prepared(text) == .failure(.badResult), "\(text.prefix(40))")
        }
    }

    // A good answer that's too long says so, as another read would only give the same.
    @Test func aTextOverTheLimitIsTooLong() {
        let long = [
            texts("a", String(repeating: "b", count: 10_001)),
            texts(String(repeating: "a", count: 10_001), "b"),
            // 5,001 emoji are 10,002 UTF-16 units.
            texts("a", String(repeating: "😀", count: 5_001)),
        ]
        for text in long { #expect(prepared(text) == .failure(.tooLong)) }
        #expect(TicketJobResult.maxText == 10_000)
        #expect(
            TicketJobFailure.tooLong.message
                == "The text is longer than the 10,000 characters Bifrost can edit.")
    }

    // A board with Windows line breaks gives texts with plain ones, so the ticket can be edited.
    @Test func windowsLineBreaksBecomePlainOnes() {
        #expect(
            prepared(texts("a\r\nb", "a\r\nc"))
                == .success(BoardTexts(current: "a\nb", new: "a\nc")))
    }

    @Test func missingMarkersAreBad() {
        let good = texts("a", "b")
        #expect(TicketJobResult.prepared(reply(good)) == .failure(.badResult))
        // The markers of the daily update aren't the ticket's.
        #expect(TicketJobResult.prepared(output(good)) == .failure(.badResult))
        #expect(TicketJobResult.prepared(ticketOutput(good, isError: true)) == .failure(.badResult))
        let noEnd = reply("\(TicketJobResult.begin)\n{\"outcome\":\"written\"}")
        #expect(TicketJobResult.applied(noEnd) == .failure(.badResult))
        #expect(TicketJobResult.applied(Data("written".utf8)) == .failure(.badResult))
        #expect(TicketJobResult.applied(ticketOutput(good)) == .failure(.badResult))
    }

    // The texts name no provider (user rule for new texts).
    @Test func theFailureTextsNameNoProvider() {
        #expect(
            TicketJobFailure.sourceUnavailable("needs-auth").message
                == "Bifrost couldn't reach the board (needs-auth), check its connection.")
        #expect(
            TicketJobFailure.badResult.message
                == "The ticket job's response didn't match the expected shape, so Bifrost ignored "
                + "it.")
        #expect(
            TicketJobFailure.claudeFailed(nil).message
                == "The ticket job stopped before it finished.")
        #expect(
            TicketJobFailure.noTool.message
                == "The board has no tool to read or update that field, check its tools in "
                + "Settings > Pull requests > Ticket edits.")
        #expect(TicketJobFailure.stopped.message == "Bifrost stopped the ticket job.")
        let all: [TicketJobFailure] = [
            .noBoard, .sourceUnavailable("failed"), .noTool, .timeout, .badResult, .tooLong,
            .claudeFailed(nil), .stopped,
        ]
        #expect(!all.contains { $0.message.contains("Claude") })
    }

    @Test func anApplyGivesWrittenOrChanged() {
        #expect(applied(#"{"outcome":"written"}"#) == .success(.written))
        #expect(applied(#"{"outcome":"changed"}"#) == .success(.changed))
        let bad = [
            #"{"outcome":"done"}"#, #"{"outcome":"written","note":"x"}"#, "{}",
            #"{"outcome":true}"#, #""written""#,
        ]
        for text in bad {
            #expect(applied(text) == .failure(.badResult), "\(text)")
        }
    }
}
