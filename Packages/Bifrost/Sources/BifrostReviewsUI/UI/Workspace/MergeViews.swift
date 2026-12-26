// The page of a resolved merge (docs/behaviour/review-window.md, "A resolved merge"). It looks like
// the page of a fix. Every rule is in ReviewMerge.
import BifrostFoundation
import BifrostLook
import BifrostReviews
import SwiftUI

struct MergeView: View {
    let page: ReviewPage
    // The merge the question is about.
    @State private var asked: CommitID?
    @State private var asksToDiscard = false
    private var merge: ReviewMerge { page.merge }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageBar(back: page.section.title) {
                merge.close()
            } actions: {
                if let open = merge.open {
                    Button("Discard merge\u{2026}") { asksToDiscard = true }
                        .disabled(!merge.canDiscard)
                        .help(MergeText.discards)
                    Button("Push merge\u{2026}") { asked = open.commit }
                        .buttonStyle(SheetButton(main: true))
                        .disabled(!merge.canPush)
                        .help(page.links.sendsFixes ? "" : FixText.isTurnedOff)
                }
            }
            PageColumns {
                about
            } code: {
                if merge.shown != nil {
                    CommitCodeView(code: merge.code, page: page)
                } else if merge.problem == nil {
                    DiffNote(text: "Loading merge\u{2026}")
                }
            }
        }
        .look(.name)
        .background(Look.page.color)
        .sheet(isPresented: asks) {
            if let open = merge.open { PushMergeSheet(merge: open, page: page) { asked = nil } }
        }
        .alert(MergeText.discardTitle, isPresented: $asksToDiscard) {
            Button("Discard merge", role: .destructive) { merge.discard() }
            // Return never discards.
            Button("Cancel", role: .cancel) {}.keyboardShortcut(.defaultAction)
        } message: {
            Text(MergeText.discards)
        }
        // One that closed by itself doesn't come back by itself.
        .onChange(of: asks.wrappedValue) { _, asks in if !asks { asked = nil } }
    }

    private var asks: Binding<Bool> {
        Binding(
            get: { asked != nil && merge.canPush && merge.open?.commit == asked },
            set: { if !$0 { asked = nil } })
    }

    @ViewBuilder private var about: some View {
        let problem = merge.problem
        if let open = merge.open {
            VStack(alignment: .leading, spacing: 4) {
                Text("Resolved merge").look(.heading, Look.strong)
                    .accessibilityAddTraits(.isHeader)
                Text(verbatim: MergeText.title(open)).look(.name, Look.second)
            }
        }
        if let problem {
            SheetNote(
                icon: "exclamationmark.triangle", colour: Look.needsYou,
                title: MergeText.problem(problem)
            ) {
                if case .notRead = problem { Button("Try again") { merge.tryAgain() } }
            }
        }
        if let open = merge.open {
            VStack(alignment: .leading, spacing: 8) {
                if let shown = merge.shown {
                    Text(MergeText.files(open, shown)).look(.name)
                    ForEach(shown.oneSided, id: \.path) {
                        Text(verbatim: $0.message).look(.name, Look.needsYou)
                    }
                }
                if problem == nil {
                    Text(MergeText.waits(open)).look(.name, Look.second)
                    Text(MergeText.pushes(open)).look(.name, Look.second)
                }
            }
            .lineSpacing(3)
        }
        if merge.asksAboutPushes {
            VStack(alignment: .leading, spacing: 8) {
                Text(MergeText.question).look(.note)
                HStack(spacing: 8) {
                    ForEach([true, false], id: \.self) { yes in
                        Button(yes ? "Yes" : "No") { merge.answerPushes(yes) }
                            .help(MergeText.answer(yes))
                    }
                }
                .buttonStyle(SheetButton(small: true))
            }
        }
    }
}

// What goes, before it does, as for a fix. What else stands before the push is in the round.
struct PushMergeSheet: View {
    let merge: WaitingMerge
    let page: ReviewPage
    let close: () -> Void

    var body: some View {
        PushSheet(
            title: "Push this merge?", facts: facts, button: "Push merge",
            canPush: page.merge.canPush, page: page,
            push: {
                close()
                page.merge.push(click: UserClick())
            }, close: close)
    }

    private var facts: [SheetFacts.Fact] {
        let (branch, target) = (
            withoutHiddenCharacters(merge.branch), withoutHiddenCharacters(merge.target)
        )
        let files = SheetText.files(merge.files).map {
            SheetFacts.Fact(label: "Conflicts", value: "Resolved in \($0)")
        }
        return [
            SheetFacts.Fact(label: "Commit", value: "\(merge.commit.short), a merge commit"),
            SheetFacts.Fact(label: "Branch", value: "\(branch), on top of \(merge.head.short)"),
            SheetFacts.Fact(label: "Brings in", value: "\(target) up to \(merge.base.short)"),
        ] + [files].compactMap(\.self) + [
            // Whose isn't known here.
            SheetFacts.Fact(
                label: "Approvals", value: "any it has",
                warning: "May dismiss")
        ]
    }
}
