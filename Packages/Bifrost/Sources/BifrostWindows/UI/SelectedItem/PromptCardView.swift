// What the session waits for, or what went wrong (docs/behaviour/actions.md, "What the session
// waits for"). It's right under the header, so it's in view in a low panel too, and it's in no
// other place.
import BifrostLook
import BifrostSessions
import SwiftUI

struct PromptCardView: View {
    let card: PromptCard
    // Somebody dismissed it.
    let isGrey: Bool
    let style: PanelStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch card {
            case .questions(let questions):
                ForEach(Array(questions.enumerated()), id: \.offset) { index, question in
                    QuestionView(question: question, style: style)
                        .padding(.top, index == 0 ? 0 : style.points(11))
                }
            case .approval(let label, let text):
                Text(label).foregroundStyle(SoftLook.second.color)
                Text(verbatim: text)
                    .font(style.font(.code)).tracking(0)
                    .lineSpacing(style.points(3))
                    .foregroundStyle(SoftLook.strong.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, style.points(9))
                    .padding(.vertical, style.points(6))
                    .background(SoftLook.field.color)
                    .overlay {
                        Rectangle().strokeBorder(Look.hairline.color, lineWidth: 1)
                            .accessibilityHidden(true)
                    }
                    .padding(.top, style.points(4))
            case .error(let text):
                Text(verbatim: text)
                    .font(style.font(.prose)).tracking(0)
                    .lineSpacing(style.points(3))
                    .foregroundStyle(SoftLook.strong.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.leading, style.points(16))
        .padding(.trailing, style.points(DetailsSize.side))
        .padding(.top, style.points(10))
        .padding(.bottom, style.points(12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            LinearGradient(
                colors: [colour.opacity(0.17).color, colour.opacity(0.06).color],
                startPoint: .leading, endPoint: .trailing)
        }
        .overlay(alignment: .leading) { colour.color.frame(width: style.points(3)) }
    }

    private var colour: TokenColour {
        if isGrey { return SoftLook.second }
        return if case .error = card { Look.failed } else { Look.needsYou }
    }
}

// One in ordinary words is part of a response, so it's Markdown as well.
private struct QuestionView: View {
    let question: SessionQuestion
    let style: PanelStyle

    var body: some View {
        // SwiftUI asks for the place of the dash outside the main actor.
        let middle = style.points(4)
        VStack(alignment: .leading, spacing: 0) {
            Prose(question.text, label: "Question", panel: style.metrics)
            ForEach(Array(question.choices.enumerated()), id: \.offset) { index, choice in
                HStack(alignment: .firstTextBaseline, spacing: style.points(9)) {
                    SoftLook.second.color
                        .frame(width: style.points(5), height: 1)
                        .alignmentGuide(.firstTextBaseline) { _ in middle }
                        .accessibilityHidden(true)
                    Text(verbatim: choice)
                        .font(style.font(.prose)).tracking(0)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, style.points(index == 0 ? 7 : 5))
            }
        }
    }
}
