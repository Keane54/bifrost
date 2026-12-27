// The sheet of Ready for review, which says who's asked before you click. All it knows is in
// ReadyModel.
import BifrostFoundation
import BifrostLook
import BifrostReviews
import SwiftUI

struct ReadySheet: View {
    let model: ReadyModel
    let account: String?
    let close: () -> Void

    var body: some View {
        SheetFrame(title: ReadyText.make, width: SheetLook.narrow) {
            Text(verbatim: "\(model.pr.repo.name) #\(model.pr.number)")
        } accessory: {
            EmptyView()
        } content: {
            VStack(alignment: .leading, spacing: 16) {
                if !facts.isEmpty { SheetFacts(facts: facts) }
                said
            }
            .padding(EdgeInsets(top: 14, leading: 20, bottom: 18, trailing: 20))
            .frame(maxWidth: .infinity, alignment: .leading)
        } foot: {
            Spacer(minLength: 12)
            Button(model.action == .make && !model.isRunning ? "Cancel" : "Close", action: close)
                .buttonStyle(SheetButton())
                .keyboardShortcut(.cancelAction)
            if let action = model.action {
                Button(action.title) { Task { await model.act(action, click: UserClick()) } }
                    .buttonStyle(SheetButton(main: true))
                    .disabled(!model.canAct)
            }
        }
        // Not a task of the view, as that one's stopped half way when the next result comes.
        .onChange(of: model.result) { Task { await model.resultChanged() } }
    }

    // What goes, for as long as there's something to send. GitHub asks the code owners by itself at
    // that moment, and doesn't say beforehand who they are.
    private var facts: [SheetFacts.Fact] {
        guard model.action != .tryAgain, model.action != nil, let shown = model.shown
        else { return [] }
        return [
            SheetFacts.Fact(label: "What goes", value: "Takes the pull request out of draft"),
            SheetFacts.Fact(label: "Reviewers", value: ReadyText.reviewers(shown.asked)),
            SheetFacts.Fact(label: "Code owners", value: "May be asked as well"),
        ] + (account.map { [SheetFacts.Fact(label: "Account", value: $0)] } ?? [])
    }

    // What it's doing, what became of it, or why there's nothing to click.
    @ViewBuilder private var said: some View {
        let lines = [model.status, model.reason].compactMap(\.self)
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(lines, id: \.self) { line in
                    Text(line).look(.name, line == lines.first ? SoftLook.strong : SoftLook.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
