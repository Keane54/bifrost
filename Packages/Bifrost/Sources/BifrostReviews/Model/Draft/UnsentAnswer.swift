// What you've typed for the agent and not sent, in that PR's file (SavedReview;
// docs/behaviour/review-window.md, "Answering Huginn"): an answer, a "Something else" or the
// notes of Revise. It belongs to the one question it was typed for, so a later question about the
// same comment starts with an empty box.
import BifrostFoundation
import Foundation

// One question of a PR, a proposal included. Every round asks with a time of its own, and that
// stays the same whatever happens to the question afterwards.
package struct AskedQuestion: Sendable, Hashable {
    package let card: CardID
    // In milliseconds, as the files have it, so it's the same before and after a restart.
    fileprivate let at: Int
    // The commit whose checks it's about, for the question about CI.
    fileprivate let head: CommitID?

    fileprivate init(_ card: CardID, at: Date, head: CommitID?) {
        self.card = card
        self.at = Int((at.timeIntervalSince1970 * 1000).rounded())
        self.head = head
    }

    package init(_ item: NodeID, _ question: Question) {
        self.init(.item(item), at: question.at, head: nil)
    }

    package init(_ question: CIQuestion) {
        self.init(.ci, at: question.at, head: question.head)
    }
}

extension PRState {
    // Everything the agent has asked that isn't settled yet. One you've answered counts too, as it
    // can still come back when the round that took the answer doesn't work out.
    var asked: Set<AskedQuestion> {
        var asked = Set(questions.map { AskedQuestion($0.key, $0.value) })
        if let question = ci?.question { asked.insert(AskedQuestion(question)) }
        return asked
    }
}

package struct UnsentAnswer: Sendable, Equatable {
    package let question: AskedQuestion
    // Empty only when you've cleared a box that starts with the answer of an earlier round.
    package var text: String
    private var unknown = UnknownFields()

    package init(_ question: AskedQuestion, text: String) {
        self.question = question
        self.text = text
    }

    package var isNothing: Bool { text.trimmed().isEmpty && unknown.values.isEmpty }
}

extension UnsentAnswer {
    init?(_ value: JSONValue) {
        guard let fields = value.object, let at = fields["at"]?.time,
            let text = fields["text"]?.string
        else { return nil }
        // It's about a comment or about the checks of a commit, and never both.
        switch (fields["item"], fields["head"]) {
        case (let item?, nil):
            guard let item = item.nodeID else { return nil }
            question = AskedQuestion(.item(item), at: at, head: nil)
        case (nil, let head?):
            guard let head = head.commitID else { return nil }
            question = AskedQuestion(.ci, at: at, head: head)
        default: return nil
        }
        self.text = text
        unknown = UnknownFields(fields, known: ["item", "head", "at", "text"])
    }

    var json: JSONValue {
        var fields: [String: JSONValue] = ["at": .int(question.at), "text": .string(text)]
        if let item = question.card.item { fields["item"] = .string(item.text) }
        if let head = question.head { fields["head"] = .string(head.hex) }
        return .object(unknown.merged(with: fields))
    }
}
