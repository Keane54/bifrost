// How something stands, as a mark you can tell apart without its colour: met is a filled tick,
// broken a filled cross, worth a look a filled exclamation mark, waiting for an approval a person,
// running a ring with a piece of it, skipped a ring with a dash, and unknown a dashed ring with a
// question mark.
import BifrostLook
import SwiftUI

struct StateIcon: View {
    let state: MergeNeed.State
    var size: CGFloat = 14

    var body: some View {
        Group {
            switch state {
            case .failed: symbol("xmark.circle.fill", Look.failed)
            case .passed: symbol("checkmark.circle.fill", Look.passed)
            case .warning: symbol("exclamationmark.circle.fill", Look.needsYou)
            case .approval:
                Image(systemName: "person").resizable().scaledToFit().fontWeight(.semibold)
                    .foregroundStyle(Look.asked.color)
                    .padding(size / 14)
            case .skipped:
                Image(systemName: "minus.circle").resizable().fontWeight(.medium)
                    .foregroundStyle(Look.second.color)
            case .running:
                ZStack {
                    Circle().strokeBorder(Look.needsYou.opacity(0.3).color, lineWidth: 1.5)
                    Circle().inset(by: 0.75).trim(from: 0, to: 0.3)
                        .stroke(Look.needsYou.color, lineWidth: 1.5)
                        .rotationEffect(.degrees(-90))
                }
            case .unknown:
                ZStack {
                    Circle().strokeBorder(
                        Look.second.color, style: StrokeStyle(lineWidth: 1.2, dash: [2.2, 1.8]))
                    Text(verbatim: "?").font(.system(size: size * 0.6, weight: .semibold))
                        .foregroundStyle(Look.second.color)
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func symbol(_ name: String, _ colour: TokenColour) -> some View {
        Image(systemName: name).resizable().symbolRenderingMode(.palette)
            .foregroundStyle(Look.page.color, colour.color)
    }

    static func word(_ state: MergeNeed.State) -> String {
        switch state {
        case .failed: "Failed"
        case .warning: "Warning"
        case .approval: "Waiting"
        case .running: "Running"
        case .unknown: "Unknown"
        case .passed: "Met"
        case .skipped: "Skipped"
        }
    }
}

extension View {
    // A state icon in the middle of the first line of the text beside it, in a stack that's
    // aligned by the first baseline.
    func onTextLine() -> some View {
        alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
    }
}
