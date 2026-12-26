// Update branch: its row in Overview, and the sheet, which says what goes to GitHub, on which
// branch and as whom, and what comes in with it. All they know is in UpdateModel.
import BifrostFoundation
import BifrostLook
import BifrostReviews
import SwiftUI

// Under the branch in Overview, and only there when it has something to say.
struct BranchUpdateRow: View {
    let page: ReviewPage

    var body: some View {
        let (isOffered, note) = (page.branchOffer == .offered, page.branchNote)
        if isOffered || note != nil {
            GridRow {
                Text("").accessibilityHidden(true)
                HStack(spacing: 8) {
                    if isOffered {
                        Button("Update branch\u{2026}") { page.updateBranch() }
                            .buttonStyle(SheetButton(small: true))
                    }
                    if let note { Text(note).look(.name, Look.second) }
                }
            }
        }
    }
}

struct UpdateSheet: View {
    let model: UpdateModel
    let page: ReviewPage
    let close: () -> Void

    var body: some View {
        SheetFrame(title: "Update branch", width: SheetLook.narrow) {
            Text(verbatim: "\(model.pr.repo.name) #\(model.pr.number)")
        } accessory: {
            EmptyView()
        } content: {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !facts.isEmpty { SheetFacts(facts: facts) }
                    if let title = model.incomingTitle { incoming(title) }
                    said
                }
                .padding(EdgeInsets(top: 14, leading: 20, bottom: 18, trailing: 20))
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
        } foot: {
            if let url = model.comparison {
                Link("View what came in on GitHub", destination: url).buttonStyle(SheetLink())
            }
            Spacer(minLength: 12)
            Button(model.action == .update && !model.isRunning ? "Cancel" : "Close", action: close)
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
        .onChange(of: page.list.lastPoll) { Task { await model.polled() } }
    }

    // What goes, for as long as there's something to update.
    private var facts: [SheetFacts.Fact] {
        guard !model.effects.isEmpty, let shown = model.shown else { return [] }
        let (branch, target) = (clean(shown.branch), clean(shown.target))
        var facts = [
            SheetFacts.Fact(label: "What goes", value: "A merge commit with the latest \(target)"),
            SheetFacts.Fact(label: "Branch", value: "\(branch), on top of \(shown.head.short)"),
        ]
        if let account = page.list.account {
            facts.append(SheetFacts.Fact(label: "Account", value: account))
        }
        if !shown.approvers.isEmpty {
            let names = shown.approvers.map(clean).joined(separator: ", ")
            facts.append(
                SheetFacts.Fact(
                    label: "Approvals", value: "the approval of \(names)",
                    warning: "May dismiss"))
        }
        return facts + [SheetFacts.Fact(label: "Checks", value: "May run again")]
    }

    private func clean(_ text: String) -> String { withoutHiddenCharacters(text) }

    private func incoming(_ title: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).look(.name, Look.strong, .semibold).padding(.bottom, 6)
                .accessibilityAddTraits(.isHeader)
            ForEach(model.commits, id: \.id) { commit in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(commit.id.short).look(.name, Look.second)
                        .frame(minWidth: 56, alignment: .leading)
                    Text(clean(commit.headline)).look(.name)
                        .help(clean(commit.headline))
                    Spacer(minLength: 0)
                    Text(clean(commit.author ?? "")).look(.name, Look.second)
                        .layoutPriority(1)
                }
                .lineLimit(1)
                .frame(height: 26)
                .accessibilityElement(children: .combine)
            }
            if model.more > 0 {
                Text("\(model.more) more").look(.name, Look.second).frame(height: 26)
            }
        }
    }

    // What it's doing, what became of it, or why there's nothing to update.
    @ViewBuilder private var said: some View {
        let lines = [model.status, model.reason].compactMap(\.self) + model.approvals
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(lines, id: \.self) { line in
                    Text(line).look(.name, line == lines.first ? Look.strong : Look.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
