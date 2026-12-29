// What the next review of a pull request gets to know of the ones before it, and what that does to
// its result (docs/behaviour/reviews.md, "A later review").
// - The agent gets what was found before and what became of it. One that it gives again has the ID
//   of the old one, or simply the same words about the same lines.
// - What you dismissed stays dismissed, what's in your draft isn't there twice, and one that's
//   still open keeps its tick and your words. Those leave the old review in the same save.
// - One that you've sent and that's still there comes back with its conversation, without a tick.
//   Without one it's there as any other, as the verdict counts it.
// - What you've edited or put in your draft is never dropped. When the agent doesn't say it again,
//   it says so (SavedFinding.isWithdrawn).
// - The IDs are looked up when a result is saved, as you can have changed the findings since the
//   agent got them. One that isn't there is as if the agent hadn't named any.
import BifrostFoundation

// A finding of an earlier review as the next one gets it: the agent's own words, and yours beside
// them when you've changed them.
package struct EarlierFinding: Sendable, Equatable {
    package enum State: String, Sendable {
        case open, dismissed, draft, sent
    }

    package static let limit = 100

    package var id: String
    package var state: State
    package var finding: Finding
    // The commit its lines are of.
    package var commit: CommitID
    package var edited: String?
    // The link of the conversation that has the point.
    package var thread: String?

    var json: JSONValue {
        let place = finding.place
        return [
            "id": .string(id), "state": .string(state.rawValue),
            "kind": .string(finding.kind.rawValue), "path": .text(place?.path),
            "startLine": place?.startLine.map(JSONValue.int) ?? .null,
            "line": place.map { .int($0.line) } ?? .null, "side": .text(place?.side.rawValue),
            "commit": .string(commit.hex), "body": .string(finding.body),
            "edited": .text(edited), "thread": .text(thread),
        ]
    }
}

// What the result of a review is checked against.
extension ReviewInput {
    // The finding with who has made its point already. A link that isn't in the discussion counts
    // as none. When it's the conversation of one that you sent, it's that one.
    func named(_ finding: Finding, thread: String?) -> Finding {
        guard let thread, let login = discussion.author(of: thread) else { return finding }
        var finding = finding
        finding.raised = RaisedPoint(url: thread, login: login)
        finding.earlier =
            finding.earlier
            ?? earlierFindings.first { $0.state == .sent && $0.thread == thread }?.id
        return finding
    }

    // Only a bug does, and one that you've dismissed stays dismissed.
    func asksForChanges(_ finding: Finding) -> Bool {
        finding.kind == .bug
            && !earlierFindings.contains { $0.state == .dismissed && $0.id == finding.earlier }
    }
}

extension SavedReview {
    // What the next review gets, newest first.
    package var earlierFindings: [EarlierFinding] {
        known().prefix(EarlierFinding.limit).map {
            EarlierFinding(
                id: $0.finding.id, state: $0.state, finding: $0.finding.finding,
                commit: $0.finding.origin?.commit ?? $0.run.commit, edited: $0.finding.edited,
                thread: $0.finding.raised?.url)
        }
    }

    private struct Known {
        var run: ReviewRun
        var finding: SavedFinding
        var state: EarlierFinding.State
    }

    // One that came back is here as its newest copy alone, as the first one would dismiss again
    // what you've brought back since. besides: the review whose findings are being updated.
    private func known(besides updated: String? = nil) -> [Known] {
        let old = Set(runs.flatMap(\.findings).compactMap(\.earlier))
        let runs = runs.filter { $0.id != updated }
        return runs.reversed().flatMap { run in
            run.findings.compactMap { one in
                guard !old.contains(one.id), let state = state(one, isLast: run.id == runs.last?.id)
                else { return nil }
                return Known(run: run, finding: one, state: state)
            }
        }
    }

    // An open one of a review before the last came along since, or the agent said it's fixed. A
    // comment of your draft keeps its finding as drafted once it's sent.
    private func state(_ one: SavedFinding, isLast: Bool) -> EarlierFinding.State? {
        switch one.state {
        case .open, .included: return isLast ? .open : nil
        // A rule isn't your word on this one, and it can have gone since.
        case .dismissed: return one.isByRule ? nil : .dismissed
        case .submitted: return .sent
        case .drafted:
            let isInDraft =
                one.isInSummary
                ? !draft.summary.trimmed().isEmpty
                : draft.comments.contains { $0.finding == one.id }
            return isInDraft ? .draft : .sent
        case .other: return nil
        }
    }

    // The findings of a result, each with the newest copy of the one that the agent names.
    func named(_ found: [SavedFinding]) -> [SavedFinding] {
        found.map { one in
            guard var id = one.earlier else { return one }
            for run in runs { id = run.findings.first { $0.earlier == id }?.id ?? id }
            var one = one
            one.earlier = id
            return one
        }
    }

    // What's new to a review, as it's saved: each goes on from the one it was, if it was there.
    // An ID counts before the same words do, so nothing else takes the place of one that's named.
    mutating func sorted(
        _ found: [SavedFinding], besides updated: String? = nil
    ) -> [SavedFinding] {
        var rest = known(besides: updated)
        func take(_ matches: (SavedFinding) -> Bool) -> Known? {
            rest.firstIndex { matches($0.finding) }.map { rest.remove(at: $0) }
        }
        var old = found.map { one in take { $0.id == one.earlier } }
        for (at, one) in found.enumerated() where old[at] == nil {
            old[at] = take { $0.isAgain(one) }
        }
        return zip(found, old).compactMap { one, old in
            guard let old else { return one.goingOn(from: nil) }
            if old.state == .draft {
                change(run: old.run.id) { $0.say(old.finding.id, one.raised, isWithdrawn: false) }
                return nil
            }
            // The one you sent is on GitHub, so there's nothing of it to go on from.
            if old.finding.isTaken { return one.again(old.finding) }
            change(run: old.run.id) { $0.edit(old.finding.id, nil) }
            return one.goingOn(from: old.finding)
        }
    }

    // The agent didn't say these again, and what's in your draft stays there with a word about it.
    mutating func withdrawDrafted(besides said: [SavedFinding]) {
        let said = Set(said.compactMap(\.earlier))
        for old in known() where old.state == .draft && !said.contains(old.finding.id) {
            change(run: old.run.id) {
                $0.say(old.finding.id, old.finding.raised, isWithdrawn: true)
            }
        }
    }

    // The ones you've edited go on into the new run, at the lines they were about.
    mutating func carriedOver(to new: String) -> [SavedFinding] {
        guard let last = runs.last else { return [] }
        let left = last.findings.filter { $0.edited != nil && $0.isOpen }
        for one in left { change(run: last.id) { $0.edit(one.id, nil) } }
        return left.enumerated().map { $1.withdrawn(as: "\(new)-kept-\($0)", from: last) }
    }
}
