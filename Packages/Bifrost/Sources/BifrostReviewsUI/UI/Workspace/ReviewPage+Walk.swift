// M and Shift+M on the page: what's still open, and going there (docs/behaviour/review-window.md,
// "Files"). ReviewWalk has the order. It only ever moves you, and nothing is marked or written.
import BifrostReviews

extension ReviewPage {
    // What you've ticked or finished a reply to is done until you submit.
    var walk: ReviewWalk {
        let agents = agentCards
        let talks = talkItems(talkCards, agents).filter { !$0.isResolved }
            .compactMap(\.conversation)
            .filter { !writing.isTicked($0) && writing.reply(in: $0)?.finished != true }
        let all = talks.map(WritingCardID.conversation)
            + findings.open.map { WritingCardID.finding($0.id) }
        guard !all.isEmpty else { return ReviewWalk([], files: []) }
        let open = Dictionary(all.map { ($0.text, $0) }, uniquingKeysWith: { first, _ in first })
        // The cards are in the order they're drawn in on a line.
        let inCode = (writing.cards + findings.cards).compactMap { place in
            open[place.id].flatMap { card in
                line(of: card, at: place, agents).map { ReviewWalk.Stop(card: card, line: $0) }
            }
        }
        let there = Set(inCode.map(\.card))
        let others = all.filter { !there.contains($0) }
        return ReviewWalk(
            inCode + others.map { ReviewWalk.Stop(card: $0, line: nil) },
            files: files.rows.rows.map(\.path))
    }

    // nil when there's no line to go to: it's about a whole file, a filter hides that, or it
    // couldn't be loaded. What the agent has for a conversation is only in Feedback.
    private func line(
        of card: WritingCardID, at place: CardPlace, _ agents: AgentCards
    ) -> LinePlace? {
        if case .conversation(let id) = card, agents.waits(id) { return nil }
        guard files.changes == .shown, files.row(place.path) != nil,
            !files.unloaded.contains(place.path)
        else { return nil }
        return place.under
    }

    // The next one, or the one before with -1.
    func goToStop(_ step: Int) {
        let walk = walk
        guard let stop = walk.stop(step, from: lastStop, caret: caretOfWalk) else { return }
        lastStop = ReviewWalk.Last(stop: stop, stops: walk.stops, caret: files.reading.caret)
        switch stop.card {
        case .conversation(let id):
            if let line = stop.line {
                talkFolds.fold(.inCode(id), false)
                _ = showInCode(
                    FindingPlace(path: line.path, line: line.line, side: line.side), stop.card)
            } else {
                showInFeedback(agentCards.waits(id) ? .held(.item(id)) : .comment(id.text))
            }
        // This one opens it as well.
        case .finding(let id):
            if stop.line == nil || !showInCode(ReviewGoal.finding(id)) {
                showInFeedback(.finding(id))
            }
        case .note, .privateNote, .refusal, .explain: break
        }
    }

    // On an old line that hasn't changed the caret goes by the new number, and it's still where M
    // put it.
    private var caretOfWalk: LinePlace? {
        let caret = files.reading.caret
        guard let caret, let line = lastStop?.stop.line, line.side == .left,
            line.path == caret.path, caret.side == .right,
            let changes = files.file(line.path)?.diff?.changes,
            !changes.contains(where: { $0.old.contains(line.line) })
        else { return caret }
        let moved = changes.prefix { $0.old.upperBound <= line.line }
            .reduce(0) { $0 + $1.new.count - $1.old.count }
        return caret.line == line.line + moved ? line : caret
    }
}
