// New words for a comment of yours that's on GitHub already, in that PR's file (SavedReview;
// docs/behaviour/review-window.md, "Changing what you've sent"). It has a click of its own, so it
// isn't in your draft and a submission can't hold it.
import BifrostFoundation
import Foundation

package struct CommentEdit: Sendable, Equatable, Identifiable {
    package let id: UUID
    package let comment: NodeID
    // What it said when you began. When GitHub has something else by now, somebody has changed it.
    package var was: String
    package var text: String
    private var unknown = UnknownFields()

    package init(id: UUID = UUID(), comment: NodeID, was: String, text: String) {
        self.id = id
        self.comment = comment
        self.was = was
        self.text = text
    }

    // Nothing of yours is in it.
    package var isNothing: Bool {
        (text == was || text.trimmed().isEmpty) && unknown.values.isEmpty
    }
}

extension CommentEdit {
    init?(_ value: JSONValue) {
        guard let fields = value.object,
            let id = fields["id"]?.string.flatMap(UUID.init(uuidString:)),
            let comment = fields["comment"]?.nodeID, let was = fields["was"]?.string,
            let text = fields["text"]?.string
        else { return nil }
        self.init(id: id, comment: comment, was: was, text: text)
        unknown = UnknownFields(fields, known: ["id", "comment", "was", "text"])
    }

    var json: JSONValue {
        .object(
            unknown.merged(with: [
                "id": .string(id.uuidString.lowercased()), "comment": .string(comment.text),
                "was": .string(was), "text": .string(text),
            ]))
    }
}
