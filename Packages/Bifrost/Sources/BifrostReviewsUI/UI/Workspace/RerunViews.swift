// Re-run failed beside the title of Checks, and what became of each workflow under it
// (docs/behaviour/review-window.md, "Checks").
import BifrostLook
import BifrostReviews
import SwiftUI

struct RerunButton: View {
    let page: ReviewPage

    var body: some View {
        if page.rerun.isOffered {
            Button("Re-run failed") {
                Task { await page.rerun.press(click: UserClick()) }
            }
            .buttonStyle(SheetButton(small: true))
            .disabled(!page.rerun.canPress)
            // What a press starts, or why it can't.
            .help(page.rerun.note ?? "")
            .fixedSize()
        }
    }
}

struct RerunLines: View {
    let page: ReviewPage

    var body: some View {
        let model = page.rerun
        let lines = model.lines
        if model.hold != nil || !lines.isEmpty || model.isOffered && model.couldntLoad {
            VStack(alignment: .leading, spacing: 10) {
                if let hold = model.hold {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        StateIcon(state: .warning).onTextLine()
                        Text(hold).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if !lines.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(lines) { RerunLine(line: $0, pr: page.pr) }
                    }
                }
                if model.couldntLoad, let note = model.note {
                    HStack(spacing: 8) {
                        Text(note).foregroundStyle(SoftLook.second.color)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Try again") { Task { await model.look(again: true) } }
                            .buttonStyle(SheetButton(small: true))
                    }
                }
            }
            .padding(.top, 10)
        }
    }
}

private struct RerunLine: View {
    let line: RerunModel.Line
    let pr: PRKey?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            icon.onTextLine()
            Text(line.name).font(OverviewLook.font(.name, .semibold))
                .lineLimit(1).truncationMode(.middle)
            Text(state).foregroundStyle(SoftLook.second.color).fixedSize()
            if let detail = line.detail {
                Text(detail).foregroundStyle(SoftLook.second.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if line.state == .notStarted || line.state == .unsure, let url {
                Link("Open on GitHub", destination: url).buttonStyle(QuietLink()).fixedSize()
                    .accessibilityLabel("Open \(line.name) on GitHub")
            }
        }
        .accessibilityElement(children: .contain)
    }

    // The page of the run, where the same can be done by hand.
    private var url: URL? {
        pr?.webURL.deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "actions/runs/\(line.id.value)")
    }

    private var state: String {
        switch line.state {
        case .waiting: "Waiting"
        case .starting: "Starting\u{2026}"
        case .started: "Started"
        case .notStarted: "Not started"
        case .unsure: "Checking\u{2026}"
        }
    }

    @ViewBuilder private var icon: some View {
        switch line.state {
        case .waiting: StateIcon(state: .skipped)
        case .starting, .unsure: StateIcon(state: .running)
        case .started: StateIcon(state: .passed)
        case .notStarted: StateIcon(state: .failed)
        }
    }
}
