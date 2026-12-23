// The box that several panels of Reviews type into.
import BifrostLook
import SwiftUI

// A text area of the Reviews panels: plain text of many lines, in the look of the text fields of
// the panels, with a placeholder while it is empty.
struct ReviewTextArea: View {
    @Binding var text: String
    let placeholder: String
    // The height of the area in lines.
    let lines: Int
    let style: PanelStyle

    var body: some View {
        TextEditor(text: $text)
            .font(style.font)
            .scrollContentBackground(.hidden)
            .padding(.horizontal, style.points(2))
            .padding(.vertical, style.points(2))
            .frame(minHeight: style.points(Double(lines) * 17 + 8))
            .background(alignment: .topLeading) {
                if text.isEmpty && !placeholder.isEmpty {
                    Text(placeholder)
                        .foregroundStyle(style.dim)
                        .padding(.horizontal, style.points(7))
                        .padding(.vertical, style.points(2))
                        .allowsHitTesting(false)
                }
            }
            .background(Color.black.opacity(0.35))
            .overlay { Rectangle().strokeBorder(style.edge, lineWidth: style.points(1)) }
    }
}
