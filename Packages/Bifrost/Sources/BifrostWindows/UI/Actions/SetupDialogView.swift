// The box of the Setup dialog (docs/behaviour/live.md, "The Setup dialog"): the title, the
// introduction, a row for each feature, and Done with the reload note beside it.
// SetupDialogModel gives what each row shows, and each control acts through it.
//
// Nothing moves when a row changes state. The controls share one column of a fixed size, the
// reload note uses the free space beside Done, and the texts that come and go sit at the end of
// their row. DialogLayer holds the top of the box still, so the box only grows downwards, and the
// rows scroll once they no longer fit. They scroll to a text that comes, so it never lands out of
// sight.
import BifrostLive
import BifrostLook
import BifrostSettings
import SwiftUI

struct SetupDialogView: View {
    // The size of the box in layout units. The reload note fits on one line at this width, so it
    // moves nothing. The height is the one with everything closed, and DialogLayer centres the box
    // by it. SetupDialogTests checks it against the box.
    static let width = 640.0
    static let restingHeight = 366.0

    let model: SetupDialogModel
    let style: PanelStyle
    // The height of the rows, so the box is no taller than they need.
    @State private var rowsHeight = CGFloat.zero

    var body: some View {
        VStack(alignment: .leading, spacing: style.points(12)) {
            DialogTitle(text: model.mode.title, style: style)
            Text(SetupRow.intro).fixedSize(horizontal: false, vertical: true)
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(SetupRow.allCases, id: \.self) { row in
                            SetupRowView(model: model, row: row, style: style)
                                .onChange(of: model.notes(row), initial: true) { _, notes in
                                    if !notes.isEmpty { proxy.scrollTo(SetupNotesID(row: row)) }
                                }
                        }
                    }
                    .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) {
                        rowsHeight = $0
                    }
                }
            }
            // With a mouse, a scroll bar takes width from the rows and would move the controls
            // when an error no longer fits, so the cut-off row is what shows there's more.
            .scrollIndicators(.never)
            .frame(maxHeight: rowsHeight)
            HStack(spacing: style.points(12)) {
                if model.needsReload {
                    DialogNote(text: LiveTexts.reloadNote, style: style)
                }
                Spacer(minLength: 0)
                Button("Done") { model.done() }
                    .buttonStyle(DialogButtonStyle(style: style))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(model.mode.title)
    }
}

// The place of the notes of a row, for the scroll to them.
private struct SetupNotesID: Hashable {
    let row: SetupRow
}

// A row: the name and the texts of the feature, and its control at the right.
private struct SetupRowView: View {
    let model: SetupDialogModel
    let row: SetupRow
    let style: PanelStyle

    var body: some View {
        HStack(alignment: .top, spacing: style.points(16)) {
            VStack(alignment: .leading, spacing: style.points(4)) {
                Text(row.name)
                    .font(style.font(13, weight: .semibold))
                    .foregroundStyle(ThemeTokens.textStrong.color)
                DialogNote(text: row.about, style: style, dim: false)
                if let secondary = row.secondary {
                    DialogNote(text: secondary, style: style)
                }
                more
                let notes = model.notes(row)
                if !notes.isEmpty {
                    VStack(alignment: .leading, spacing: style.points(4)) {
                        ForEach(notes, id: \.self) { note in
                            DialogNote(text: note, style: style, dim: false)
                                .textSelection(.enabled)
                        }
                    }
                    .id(SetupNotesID(row: row))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control.frame(width: style.points(72), height: style.points(24), alignment: .trailing)
        }
        .padding(.vertical, style.points(6))
        .overlay(alignment: .top) { EdgeLineView(metrics: style.metrics) }
        .accessibilityElement(children: .contain)
    }

    // The arrow points right while the details are closed and down while they're open.
    @ViewBuilder
    private var more: some View {
        let open = model.opened.contains(row)
        Button {
            model.opened.formSymmetricDifference([row])
        } label: {
            HStack(spacing: style.points(4)) {
                ButtonIcon(icon: .chevronRight, size: style.points(12))
                    .rotationEffect(.degrees(open ? 90 : 0))
                Text(row.moreTitle).font(style.font(12))
            }
        }
        .buttonStyle(IconButtonStyle(style: style))
        .accessibilityLabel("\(row.name): \(row.moreTitle)")
        if open {
            if row == .usage {
                ForEach(model.details(row), id: \.self) { DialogNote(text: $0, style: style) }
            } else {
                StepList(steps: model.details(row), style: style)
                    .font(style.font(12))
                    .foregroundStyle(style.dim)
            }
        }
    }

    @ViewBuilder
    private var control: some View {
        let shown = model.control(row)
        Group {
            switch shown {
            case .progress:
                ProgressView().controlSize(.small).accessibilityLabel("\(row.name): in progress")
            case .install, .retry:
                Button(shown == .install ? "Install" : "Try again") { press(shown) }
                    .buttonStyle(DialogButtonStyle(style: style))
                    .accessibilityHint(row.name)
            case .toggle(let on):
                Toggle(row.name, isOn: Binding(get: { on }, set: { _ in press(shown) }))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
            }
        }
        .disabled(model.isOff(row))
    }

    private func press(_ control: SetupControl) {
        Task { await model.press(control, row) }
    }
}
