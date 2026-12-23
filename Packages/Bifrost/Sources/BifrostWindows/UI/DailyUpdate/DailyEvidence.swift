// What stands beside a draft that Bifrost wrote from the user's repositories
// (docs/behaviour/daily-update.md, "The evidence"): the words of it, and what its buttons do. The
// view is DailyEvidenceView.
import BifrostDailyUpdate
import BifrostFoundation
import BifrostLook
import BifrostSessions
import Foundation

package enum DailyEvidence {
    package static let pickText = "Click a sentence to see where it came from."
    package static let checkText = "Check this one"
    package static let checkReason =
        "Bifrost wrote this one from the facts, or there's news since it was written."
    package static let closeNote = "Close this note"
    package static let noteTip = "Show what Bifrost knows about this."
    package static let changedText = "You changed this."
    package static let noWorkText = "This doesn't rest on any work."
    package static let newerText = "There's something newer"
    package static let useNewer = "Use it"
    package static let keepOwn = "Keep mine"
    package static let redoPart = "Redo this part"
    package static let leaveOut = "Leave out"
    package static func leaveOutTip(_ piece: Piece) -> String {
        piece.kind == .said
            ? "It stays under \(notInDraft) until you add it back."
            : "It's back once there's something new about it."
    }
    package static let notInDraft = "Not in the draft"
    package static let add = "Add"
    package static let missed = "Add something Bifrost missed"
    package static let undo = "Undo"
    package static let more = "Longer"
    package static let less = "Shorter"
    package static let sent = "See what's sent"
    package static let sentBack = "Back to the evidence"
    package static let sentNone =
        "This is from before Bifrost was started, so there's nothing to show until the next draft."
    package static let sentNothing = "Nothing was sent, as there was nothing new to write about."
    package static let sentHint =
        "This is all the agent got. Bifrost took out the links, file names and secrets it "
        + "recognised, and your files and changes weren't sent."
    package static let emptyDay =
        "Nothing new since your last update. Bifrost can't see calls or planning, so add those "
        + "yourself."
    package static let keepExample = "Use as an example"
    package static let exampleKept = "Kept as an example."
    package static let exampleFull = "You have 20 examples already. Remove one in Settings first."

    package static func name(_ fact: FactName) -> String {
        switch fact {
        case .implemented: "Implemented"
        case .inReview: "In review"
        case .reviewed: "Reviewed"
        case .merged: "Merged"
        case .released: "Released"
        case .confirmed: "Confirmed"
        }
    }

    // The five, in the order that work goes.
    package static let facts: [FactName] = [
        .implemented, .reviewed, .merged, .released, .confirmed,
    ]

    // The ones that something is known about, if only where Bifrost looked.
    package static func known(of piece: Piece) -> [FactName] {
        facts.filter { piece.facts[$0].state != .unknown || piece.facts[$0].source != nil }
    }

    package static let noStage = "No stage known yet"

    package static func word(_ state: FactState) -> String {
        switch state {
        case .yes: "Yes"
        case .no: "No"
        case .unknown: "Not known"
        }
    }

    // The tickets that the agent looked up, which is what the board got of the user's work.
    package static func board(_ tickets: [String]) -> String? {
        tickets.isEmpty ? nil : "Looked up on your board: \(tickets.joined(separator: ", "))"
    }

    // "Checkout: 6 of 7 done", which is what a sentence about the whole outcome rests on.
    package static func milestone(_ milestone: WorkMilestone) -> String {
        milestone.progress.map { "\(milestone.name): \($0.done) of \($0.total) done" }
            ?? milestone.name
    }
}

extension DailyUpdatePanelModel {
    package func fact(_ fact: Fact) -> String {
        let when = fact.state == .unknown ? nil : fact.at.map { time($0.date) }
        let source = [fact.source, when].compactMap(\.self).joined(separator: ", ")
        let word = DailyEvidence.word(fact.state)
        return source.isEmpty ? word : "\(word) (\(source))"
    }

    // The pieces to show: those of the sentence the user is in, or all that the draft tells.
    package func shownPieces(_ tab: DailySnapshot.Tab) -> [Piece] {
        guard let work = tab.work else { return [] }
        if let place = place(in: tab) {
            var seen = Set<String>()
            return place.sentences.flatMap(work.pieces(of:)).filter { seen.insert($0.id).inserted }
        }
        let unused = Set(work.unused.map(\.id))
        return work.pieces.filter { !unused.contains($0.id) }
    }

    // What isn't in the draft: the rest of the area's work, and what fits no area.
    package func otherPieces(_ tab: DailySnapshot.Tab) -> [Piece] {
        (tab.work?.unused ?? []) + (snapshot?.day?.unplaced ?? [])
    }

    // The plain sentences that Bifrost put in and that are still there.
    package func toCheck(_ tab: DailySnapshot.Tab) -> [DraftSentence] {
        (tab.work?.sentences ?? []).filter { $0.needsCheck && tab.draft.contains($0.text) }
    }

    // What goes further than the evidence. A draft that was sent needs none.
    package func notes(_ tab: DailySnapshot.Tab) -> [DraftNote] {
        guard tab.sentAt == nil, let work = tab.work, let snapshot else { return [] }
        return DraftNotes.notes(on: work, draft: tab.draft, snapshot.template)
    }

    // The evidence can be changed until the draft is sent, and not while it's being written.
    package func canChange(_ tab: DailySnapshot.Tab) -> Bool {
        tab.sentAt == nil && snapshot?.isRunning == false
    }
}
