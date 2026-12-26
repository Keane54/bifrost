import BifrostFoundation
import Foundation

// Has the drafts written from the pieces of work, checks them and puts right what's wrong
// (docs/behaviour/daily-update.md, "The writer"). It's at most two runs of the agent.
@MainActor
struct DraftWriter {
    static let rulesFile = "writer.md"
    static let styleFile = "style-maker.md"
    // The most text of examples that a suggestion for "How you write" reads.
    static let maxExamples = 12_000

    // The drafts of the areas, and what was sent for them.
    struct Written: Sendable {
        var builder: DraftBuilder
        var sent: [String]
    }

    let run: WriterRun
    let skills: URL
    let report: @MainActor (DailyRunEvent) -> Void

    func write(
        _ input: WriterInput, model: ModelChoice, refused: String?
    ) async throws(RunFailure) -> Written {
        let rules = try await rules(Self.rulesFile)
        let text = input.text(rules: rules)
        var sent = [text]
        let reply = try await run.run(text, model: model, refused: refused)
        guard let answer = WriterAnswer(reply, input: input) else { throw .badResult }
        var builder = DraftBuilder(answer, input: input)
        let fixes = builder.fixes()
        if !fixes.isEmpty {
            // Only the work that these sentences rest on goes along.
            var again = input
            let named = Set(fixes.flatMap(\.work))
            again.task = .fix(fixes)
            again.pieces = builder.pieces.filter { named.contains($0.id) }
            let text = again.text(rules: rules)
            sent.append(text)
            var better: [String: DraftSentence] = [:]
            do throws(RunFailure) {
                let reply = try await run.run(
                    text, model: model, refused: refused, limit: WriterRun.fixLimit)
                better = WriterAnswer.fixes(reply, input: again) ?? [:]
            } catch {
                // The draft is there, so what doesn't pass gets a plain sentence. At the limit of
                // the whole run too.
                if error != .stopped { report(.fixFailed(error)) }
            }
            builder.apply(better, to: fixes)
        }
        let plain = builder.sentences.values.joined().count(where: \.needsCheck)
        if !Task.isCancelled { report(plain == 0 ? .sentencesPassed : .sentencesFailed(plain)) }
        return Written(builder: builder, sent: sent)
    }

    // What "Suggest from my examples" shows. Nobody's taken it over yet.
    func style(
        from examples: [String], model: ModelChoice, refused: String?
    ) async throws(RunFailure) -> String {
        let rules = try await rules(Self.styleFile)
        var left = Self.maxExamples
        var texts: [String] = []
        for example in examples.reversed().map(Scrub.example) where !example.isEmpty {
            guard example.count <= left else { break }
            left -= example.count
            texts.append(example)
        }
        guard !texts.isEmpty else { throw .badResult }
        let list = texts.enumerated().map { "Update \($0 + 1):\n\n\($1)" }
        let reply = try await run.run(
            rules.trimmed() + "\n\n" + list.joined(separator: "\n\n---\n\n") + "\n", model: model,
            refused: refused)
        let style = TokenMask.mask(reply.trimmed(), secrets: [])
        guard !style.isEmpty else { throw .badResult }
        return String(style.prefix(DailySettings.maxStyle)).trimmed()
    }

    private func rules(_ name: String) async throws(RunFailure) -> String {
        let file = skills.appending(path: "skills/bifrost-daily-update/\(name)")
        let text = await BlockingExecutor.run { try? String(contentsOf: file, encoding: .utf8) }
        guard let text else { throw .claudeFailed(DailyRunner.notPrepared) }
        return text
    }
}
