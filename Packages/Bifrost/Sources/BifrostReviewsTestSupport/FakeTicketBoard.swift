import BifrostReviews
import BifrostTestSupport
import Testing

// The ticket board of the tests: it records each call and answers with what the test set, and no
// job runs. A test can hold each call at the gate, to change the state while a job runs, and the
// board counts the most jobs it saw at once.
@MainActor
package final class FakeTicketBoard: TicketBoard {
    package enum Call: Sendable, Equatable {
        case prepare(key: String, field: TicketField, change: String)
        case apply(key: String, field: TicketField, expected: String, new: String)
    }

    package var name: String? = "board"
    // The fields a proposal may edit.
    package var fields = Set(TicketField.allCases)
    // The texts of each ticket by key. A key with none fails its prepare.
    package var texts: [String: TicketTexts] = [:]
    // The tickets whose field is too long to edit.
    package var tooLong: Set<String> = []
    // Why no prepare can run for now, whatever its texts are.
    package var wait: TicketWait?
    // The answer of each apply. nil fails it.
    package var write: TicketWrite? = .written
    // The field's text on the board, by key. An apply of a key that has one acts as the real job
    // does: a field that holds the new text already gives written with no write, one that doesn't
    // hold the expected text gives changed, and otherwise it writes the new text and answers with
    // write, so a nil write is a job that failed after its write.
    package var fieldTexts: [String: String] = [:]
    // The new texts that the apply jobs wrote to fieldTexts, in order.
    package private(set) var writes: [String] = []
    // Holds each call until the test opens it, when set.
    package var gate: TestGate?
    package private(set) var calls: [Call] = []
    // The jobs that run now, and the most that ran at once.
    package private(set) var running = 0
    package private(set) var mostAtOnce = 0

    package init() {}

    package func canEdit(_ field: TicketField) -> Bool {
        name != nil && fields.contains(field)
    }

    package func prepare(_ pr: PRKey, key: String, field: TicketField, change: String) async
        -> TicketRead
    {
        calls.append(.prepare(key: key, field: field, change: change))
        await job()
        if wait != nil { return .later }
        if tooLong.contains(key) { return .tooLong }
        return texts[key].map(TicketRead.texts) ?? .failed
    }

    package func apply(
        _ pr: PRKey, key: String, field: TicketField, expected: String, new: String
    ) async -> TicketWrite? {
        calls.append(.apply(key: key, field: field, expected: expected, new: new))
        await job()
        guard let held = fieldTexts[key] else { return write }
        if held == new { return .written }
        guard held == expected else { return .changed }
        fieldTexts[key] = new
        writes.append(new)
        return write
    }

    // One job: it waits at the gate, if there's one, and counts while it runs.
    private func job() async {
        running += 1
        mostAtOnce = max(mostAtOnce, running)
        await gate?.pass()
        running -= 1
    }
}
