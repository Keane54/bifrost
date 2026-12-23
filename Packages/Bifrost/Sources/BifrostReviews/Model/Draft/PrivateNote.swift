// A note you keep for yourself on a PR, in that PR's file (SavedReview;
// docs/behaviour/review-window.md, "Notes"). It isn't in your draft, and a submission is only made
// of the draft, so nothing that's sent can hold one.
import BifrostFoundation
import Foundation

package struct PrivateNote: Sendable, Equatable, Identifiable {
    package let id: UUID
    // The lines it's about, as they were when you wrote it. nil: it's about the whole PR.
    package let anchor: Anchor?
    package var text: String
    private var unknown = UnknownFields()

    package init(id: UUID = UUID(), anchor: Anchor?, text: String) {
        self.id = id
        self.anchor = anchor
        self.text = text
    }

    package var isNothing: Bool { text.trimmed().isEmpty && unknown.values.isEmpty }

    // The text with its place above it.
    var placed: String {
        anchor.map { "\($0.place.path) line \($0.place.line)\n\(text)" } ?? text
    }
}

extension PrivateNote {
    init?(_ value: JSONValue) {
        guard let fields = value.object,
            let id = fields["id"]?.string.flatMap(UUID.init(uuidString:)),
            let text = fields["text"]?.string
        else { return nil }
        let anchor = Anchor(fields)
        // One with half a place would turn up as a note about the whole PR.
        if anchor == nil, !Anchor.names.isDisjoint(with: fields.keys) { return nil }
        self.init(id: id, anchor: anchor, text: text)
        unknown = UnknownFields(fields, known: Anchor.names.union(["id", "text"]))
    }

    var json: JSONValue {
        var fields = anchor?.fields ?? [:]
        fields["id"] = .string(id.uuidString.lowercased())
        fields["text"] = .string(text)
        return .object(unknown.merged(with: fields))
    }
}
