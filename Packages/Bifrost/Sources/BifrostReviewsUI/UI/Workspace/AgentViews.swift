// How the agent's buttons and icons look, and what it has in Feedback that belongs to no
// conversation (docs/behaviour/review-window.md, "Huginn's work").
import AppKit
import BifrostLook
import BifrostReviews
import SwiftUI

// How the agent's buttons look, in its own colour.
struct AgentButtonStyle: ButtonStyle {
    var isSmall = false

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, look: self)
    }

    private struct Face: View {
        let configuration: Configuration
        let look: AgentButtonStyle
        @Environment(\.isEnabled) private var isEnabled
        @State private var isPointed = false

        var body: some View {
            let isLit = isEnabled && (isPointed || configuration.isPressed)
            configuration.label
                .font(QueueLook.font(.name, .medium))
                .tracking(QueueLook.tracking)
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(SoftLook.strong.color)
                .padding(.horizontal, AgentLook.side)
                .frame(height: look.isSmall ? 24 : 26)
                .background(Look.agent.opacity(isLit ? 0.3 : 0.14).color)
                .overlay {
                    Rectangle().strokeBorder(Look.agent.opacity(0.45).color)
                        .accessibilityHidden(true)
                }
                .opacity(isEnabled ? 1 : 0.4)
                .contentShape(.rect)
                .onHover { isPointed = $0 }
        }
    }
}

enum AgentLook {
    static let side: CGFloat = 10
    static let icon: CGFloat = 14
    static let gap: CGFloat = 7
}

struct AgentIcon: View {
    let icon: AgentWork.Icon
    var size: CGFloat = 16

    var body: some View {
        Group {
            switch icon {
            case .running: StateIcon(state: .running, size: size)
            case .failed: StateIcon(state: .failed, size: size)
            case .agent, .fix: symbol("terminal", Look.agent)
            case .waiting: symbol("clock", SoftLook.second)
            case .needsYou: symbol("exclamationmark.circle", Look.needsYou)
            case .commit: symbol("circle.and.line.horizontal", SoftLook.second)
            case .reply: symbol("bubble.left", Look.agent)
            case .edit: symbol("square.and.pencil", Look.agent)
            case .conflict: symbol("arrow.triangle.branch", Look.failed)
            case .merge: symbol("arrow.triangle.merge", Look.agent)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func symbol(_ name: String, _ colour: TokenColour) -> some View {
        Image(systemName: name).font(.system(size: size - 2)).foregroundStyle(colour.color)
    }
}

// MARK: - In Feedback

// What's about something without a card in the conversations, right under Huginn's card. The one
// question that's answered in that isn't here as well, and one that's done with stays, so you still
// read how it went.
struct StraysView: View {
    let page: ReviewPage

    var body: some View {
        let inCard = page.cardQuestion
        let strays = page.strays.filter { $0.id != inCard }
        if !strays.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(strays) { card in
                    AgentPart(card: card, page: page, isStray: true).id(card.id.place)
                }
            }
        }
    }
}
