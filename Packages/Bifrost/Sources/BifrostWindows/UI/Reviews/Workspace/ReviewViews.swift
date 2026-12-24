// What several views of the review window use: a title, a comment, what couldn't be read, and the
// list of keys.
import AppKit
import BifrostLook
import BifrostReviews
import SwiftUI

struct PartTitle: View {
    let title: String

    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title).font(QueueLook.font(.heading))
            .foregroundStyle(Look.strong.color)
            .accessibilityAddTraits(.isHeader)
    }
}

// Something couldn't be read. With an earlier answer still up, it says how old that is.
struct ReadProblem: View {
    let page: ReviewPage
    let text: String
    var detail: String?
    var from: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(
                    from.map {
                        "\(text). This is from "
                            + "\(ShortTime.text($0, now: page.now, zone: page.zone))."
                    } ?? text)
                Button("Try again") { page.facts.read() }
                    .buttonStyle(LookButtonStyle(style: QueueLook.style, small: true))
            }
            if let detail {
                Text(detail).foregroundStyle(Look.second.color)
            }
        }
    }
}

// One comment: who, when and the words.
struct SaidView: View {
    let said: PRText.Talk.Said
    let page: ReviewPage

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(said.author).fontWeight(.medium)
                Text(ShortTime.text(said.at, now: page.now, zone: page.zone))
                    .foregroundStyle(Look.second.color)
            }
            Prose(said.typed, hidesHints: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// With nothing open there's nothing to say, as the list is right beside it.
struct EmptyPage: View {
    var body: some View {
        Color.clear.accessibilityHidden(true)
    }
}

// "PRQueue.swift" and "Sources/Model".
struct FileName {
    let name: String
    let folder: String

    init(_ path: String) {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        name = parts.last.map(String.init) ?? path
        folder = parts.dropLast().joined(separator: "/")
    }
}

// Every key of the window, as ? shows them.
struct ShortcutsView: View {
    let explains: Bool
    let close: () -> Void

    private static let others: [(String, String)] = [
        ("Other Side", "\u{2325}\u{2318}\u{2190}  \u{2325}\u{2318}\u{2192}"),
        ("Conversation, in Overview", "J  K"),
        ("Add to Draft", "\u{2318}\u{21a9}"),
        ("Code Size", "\u{2318}+  \u{2318}\u{2212}  \u{2318}0"),
        ("One Step Back", "Esc"),
        ("Close Window", "\u{2318}W"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Keyboard shortcuts").font(.headline)
            HStack(alignment: .top, spacing: 40) {
                Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
                    lines(ofFiles: false)
                    ForEach(Self.others, id: \.0) { title, keys in line(title, keys) }
                    if explains {
                        line("Share with \(Attribution.provider.program)", "\u{2318}\u{21a9}")
                    }
                }
                Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 6) {
                    lines(ofFiles: true)
                }
            }
            HStack {
                Spacer()
                Button("Done", action: close).keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .fixedSize()
    }

    private func lines(ofFiles: Bool) -> some View {
        let commands = ReviewCommand.allCases.filter {
            $0.keyText != nil && $0.isOfFiles == ofFiles && ($0 != .explain || explains)
        }
        return ForEach(commands, id: \.self) { line($0.title, $0.keyText ?? "") }
    }

    private func line(_ title: String, _ keys: String) -> some View {
        GridRow {
            Text(title)
            Text(keys).foregroundStyle(Look.second.color).gridColumnAlignment(.trailing)
        }
    }
}
