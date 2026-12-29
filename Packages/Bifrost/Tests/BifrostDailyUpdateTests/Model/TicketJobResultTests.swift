import BifrostFoundation
import BifrostTestSupport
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
        expectEqual(prepared(texts(current, new)), .success(BoardTexts(current: current, new: new)))
        // An empty field can get its first text.
        let first = BoardTexts(current: "", new: "Given a PR")
        expectEqual(prepared(texts("", "Given a PR")), .success(first))
        // Each text can have 10,000 UTF-16 units, as a stored ticket edit can.
        // A joiner inside an emoji sequence is fine.
        let family = "Owners: 👨\u{200D}👩\u{200D}👧"
        expectEqual(prepared(texts("a", family)), .success(BoardTexts(current: "a", new: family)))
        let long = String(repeating: "a", count: 10_000)
        expectEqual(prepared(texts(long, "b")), .success(BoardTexts(current: long, new: "b")))
        expectEqual(prepared(texts("a", long)), .success(BoardTexts(current: "a", new: long)))
    }

    @Test func aPrepareWithNoChangeIsBad() {
        expectEqual(prepared(texts("Same text", "Same text")), .failure(.badResult))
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
            expectEqual(prepared(text), .failure(.badResult), "\(text.prefix(40))")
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
        for text in long { expectEqual(prepared(text), .failure(.tooLong)) }
        expectEqual(TicketJobResult.maxText, 10_000)
        expectEqual(
            TicketJobFailure.tooLong.message,
            "The text is longer than the 10,000 characters Bifrost can edit.")
    }

    // A board with Windows line breaks gives texts with plain ones, so the ticket can be edited.
    @Test func windowsLineBreaksBecomePlainOnes() {
        expectEqual(
            prepared(texts("a\r\nb", "a\r\nc")),
            .success(BoardTexts(current: "a\nb", new: "a\nc")))
    }

    @Test func missingMarkersAreBad() {
        let good = texts("a", "b")
        expectEqual(TicketJobResult.prepared(reply(good)), .failure(.badResult))
        // The markers of the daily update aren't the ticket's.
        expectEqual(TicketJobResult.prepared(output(good)), .failure(.badResult))
        expectEqual(
            TicketJobResult.prepared(ticketOutput(good, isError: true)), .failure(.badResult))
        let noEnd = reply("\(TicketJobResult.begin)\n{\"outcome\":\"written\"}")
        expectEqual(TicketJobResult.applied(noEnd), .failure(.badResult))
        expectEqual(TicketJobResult.applied(Data("written".utf8)), .failure(.badResult))
        expectEqual(TicketJobResult.applied(ticketOutput(good)), .failure(.badResult))
    }

    // The texts name no provider (user rule for new texts).
    @Test func theFailureTextsNameNoProvider() {
        expectEqual(
            TicketJobFailure.sourceUnavailable(ConnectionProblem("board", "needs-auth")).message,
            "Bifrost couldn't reach board (needs-auth), check the connection.")
        expectEqual(
            TicketJobFailure.badResult.message,
            "The ticket job's response didn't match the expected shape, so Bifrost ignored "
                + "it.")
        expectEqual(
            TicketJobFailure.claudeFailed(nil).message,
            "The ticket job stopped before it finished.")
        expectEqual(
            TicketJobFailure.noTool.message,
            "The board has no tool to read or update that field, check its tools in "
                + "Settings > Pull requests > Ticket edits.")
        expectEqual(TicketJobFailure.stopped.message, "Bifrost stopped the ticket job.")
        let all: [TicketJobFailure] = [
            .noBoard, .sourceUnavailable(ConnectionProblem("board", "failed")), .noTool, .timeout,
            .badResult, .tooLong, .claudeFailed(nil), .stopped,
        ]
        #expect(!all.contains { $0.message.contains("Claude") })
    }

    @Test func anApplyGivesWrittenOrChanged() {
        expectEqual(applied(#"{"outcome":"written"}"#), .success(.written))
        expectEqual(applied(#"{"outcome":"changed"}"#), .success(.changed))
        let bad = [
            #"{"outcome":"done"}"#, #"{"outcome":"written","note":"x"}"#, "{}",
            #"{"outcome":true}"#, #""written""#,
        ]
        for text in bad {
            expectEqual(applied(text), .failure(.badResult), "\(text)")
        }
    }
}
