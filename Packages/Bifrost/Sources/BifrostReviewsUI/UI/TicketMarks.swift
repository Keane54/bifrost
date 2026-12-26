// The new text of a ticket edit with its changes marked.
import BifrostLook
import BifrostReviews
import SwiftUI

@MainActor
enum TicketMarks {
    // A ticket edit's new text with what it puts in tinted green and what it takes out struck
    // through in red. A removed piece gets a space on a side where its neighbour has none, so it
    // doesn't run into the words around it. With no pieces it's the new text, plain.
    static func text(_ pieces: [TextPiece]?, new: String) -> AttributedString {
        guard let pieces else { return AttributedString(new) }
        var text = AttributedString()
        for (index, piece) in pieces.enumerated() {
            var part = AttributedString(piece.text)
            switch piece.mark {
            case .kept:
                break
            case .inserted:
                part.foregroundColor = ThemeTokens.textInsert.color
                part.backgroundColor = ThemeTokens.textInsertTint.color
            case .removed:
                part.foregroundColor = ThemeTokens.diffRemove.color
                part.strikethroughStyle = Text.LineStyle.single
                if let before = pieces[..<index].last?.text.last, !before.isWhitespace {
                    text += AttributedString(" ")
                }
                if let after = pieces.dropFirst(index + 1).first?.text.first,
                    after.isLetter || after.isNumber
                {
                    part += AttributedString(" ")
                }
            }
            text += part
        }
        return text
    }
}
