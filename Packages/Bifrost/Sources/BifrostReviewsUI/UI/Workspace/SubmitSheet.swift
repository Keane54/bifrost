// The submission sheet (docs/behaviour/review-window.md, "Submitting"): what goes to GitHub on one
// side, and what stays in Bifrost on the other. What it sends, and when, is all in SubmitModel.
// This only draws it, and never lets you press more than the model does.
import BifrostFoundation
import BifrostLook
import BifrostReviews
import SwiftUI

// The sheet over the review window. What an approval needs is what's on the screen right now.
struct SubmitView: View {
    let model: SubmitModel
    let page: ReviewPage
    let close: () -> Void

    var body: some View {
        SubmitSheet(
            model: model, about: about, openOnGitHub: { page.links.openOnGitHub?(model.pr) },
            remove: remove, see: see, open: open, close: close
        )
        .onChange(of: page.comparisonShown, initial: true) { model.look = $1 }
    }

    private var branch: String { page.facts.head?.value?.read.headRef ?? "the branch" }

    // What's left to view in the comparison on the screen. On your own there's nothing to approve.
    private var left: String? {
        let scope: ReviewScope = page.files.isSince ? .sinceReview : .all
        let lines = page.files.leftLines
        guard !model.facts.isOwn,
            let line = lines.first(where: { $0.scope == scope }) ?? lines.last, !line.isDone
        else { return nil }
        return line.full
    }

    private var about: SubmitSheet.About {
        let (draft, thread) = (page.writing.draft, page.writing.thread)
        let (now, account) = (model.facts.now, model.facts.account)
        let going =
            model.isLocked
            ? SheetText.going(
                model.operations, step: model.step, branch: branch, commit: now.head.short,
                account: account, thread: thread)
            : SheetText.going(
                draft, push: model.changes, branch: branch, head: now.head, account: account,
                thread: thread)
        return SubmitSheet.About(
            branch: page.facts.head?.value?.read.headRef, going: going,
            staying: SheetText.staying(
                draft, notes: page.notes.all, findings: page.findings.open, thread: thread),
            foot: SheetText.foot(left: left, agents: page.findings.agentsWords),
            wait: SheetText.approveWait(
                news: page.files.news, checks: page.facts.head?.value?.read.checks,
                hasLooked: model.look != nil))
    }

    private func remove(_ part: SheetText.Going.Part) {
        switch part {
        case .text(let id): page.writing.delete(id)
        case .tick(let conversation): page.writing.resolve(conversation, false)
        case .fix(let id): page.writing.takeOut([id])
        }
    }

    // Goes to what an approval waits for.
    private func see(_ place: SheetText.ApproveWait.Place) {
        // Only the target has changed, so nothing you've seen says what's in it now.
        let isRetargeted = page.files.news.map { $0.commit == nil } ?? false
        close()
        switch place {
        case .checks: page.section = .checks
        case .changes: page.section = .files
        case .newChanges:
            page.section = .files
            page.files.load(isRetargeted ? .all : nil, latest: true, toFirstNotViewed: isRetargeted)
        }
    }

    // Goes on with a text that isn't finished, where its box is.
    private func open(_ entry: SheetText.Staying) {
        guard let box = entry.box else { return }
        close()
        let place = page.writing.draft.comments.first { $0.id == box }?.anchor.place
        if let place, page.files.row(place.path) != nil {
            page.section = .files
            page.files.go(to: place, takesFocus: false, card: .note(box))
        } else {
            page.section = .feedback
        }
        page.writing.edit(box)
    }
}

package struct SubmitSheet: View {
    // What the page knows and the model doesn't, as plain values.
    package struct About: Equatable {
        // The pull request's own branch, once it's known.
        package var branch: String?
        package var going: [SheetText.Going] = []
        package var staying: [SheetText.Staying] = []
        package var foot: String?
        // Why nothing can be approved now.
        package var wait: SheetText.ApproveWait?
    }

    @Bindable var model: SubmitModel
    let about: About
    let openOnGitHub: () -> Void
    let remove: (SheetText.Going.Part) -> Void
    let see: (SheetText.ApproveWait.Place) -> Void
    let open: (SheetText.Staying) -> Void
    let close: () -> Void

    // On your own pull request there's nothing to decide, as GitHub only takes comments.
    private var decides: Bool {
        !model.facts.isOwn && (!model.isLocked || model.needsApproval)
    }

    package var body: some View {
        SheetFrame(title: model.heading, width: SheetLook.wide) {
            subtitle
        } accessory: {
            Button(action: openOnGitHub) {
                ButtonIcon(icon: .externalLink, size: 14).frame(width: 24, height: 24)
            }
            .buttonStyle(IconButtonStyle(style: SheetLook.style))
            .help("Open on GitHub")
            .accessibilityLabel("Open on GitHub")
        } content: {
            SheetSides(account: model.facts.account, stays: about.staying, open: open) { goes }
        } foot: {
            VStack(alignment: .leading, spacing: 2) {
                if let whyNot {
                    Text(verbatim: whyNot)
                        .look(.name, model.step == nil ? SoftLook.text : SoftLook.second)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if model.step == nil, let text = about.foot { Text(text).lineLimit(1) }
            }
            // Room for both, so the sheet stays as it is when the first one goes.
            .frame(minHeight: 36, alignment: .leading)
            Spacer(minLength: 12)
            if model.isWaiting {
                Button("Cancel") { model.stopWaiting() }.buttonStyle(SheetButton())
            }
            Button(model.isLocked || model.isSubmitted ? "Close" : "Cancel", action: close)
                .buttonStyle(SheetButton())
                .keyboardShortcut(.cancelAction)
            Button(model.needsDecision ? "Submit review" : model.button) {
                Task { await model.act(click: UserClick()) }
            }
            .buttonStyle(SheetButton(main: true))
            .disabled(whyNot != nil)
            .help(whyNot ?? "")
        }
        .task(id: model.toPrepare) { await model.prepare() }
        .onDisappear { model.stopWaiting() }
    }

    // An approval that would be refused isn't offered. Looking for one that went is.
    private var whyNot: String? { model.whyNot(about.wait?.title) }

    private var subtitle: Text {
        let now = model.facts.now
        let what = "\(now.key.repo.name) #\(now.key.number) at \(now.head.short)"
        let target = withoutHiddenCharacters(now.target)
        guard let branch = about.branch else { return Text(verbatim: "\(what), into \(target)") }
        return Text(verbatim: "\(what), \(withoutHiddenCharacters(branch)) \u{2192} \(target)")
    }

    // MARK: - What goes

    @ViewBuilder private var goes: some View {
        VStack(alignment: .leading, spacing: 10) {
            if decides { decision }
            if decides {
                // What this copy of Bifrost never does comes before what an approval waits for.
                if let off = model.whyOff {
                    Text(verbatim: off).look(.note, SoftLook.second)
                } else if let wait = about.wait {
                    approveWait(wait)
                }
            }
            if decides, let notRead = model.notRead {
                Text(verbatim: notRead).look(.note, SoftLook.second)
            }
            if model.step == nil { trouble }
            if !model.isLocked { summary }
        }
        .padding(.bottom, 12)
        ForEach(about.going) { going in
            GoingRow(going: going, drop: drop(going))
        }
        if !model.isLocked, !model.reviewers.isEmpty { reviewers }
        if about.going.contains(where: { $0.kind == .push && $0.state == nil }) {
            Hairline(colour: Look.rowLine)
            Text(SheetText.checksAgain).look(.second, SoftLook.second).padding(.top, 9)
        }
    }

    private func drop(_ going: SheetText.Going) -> (() -> Void)? {
        guard !model.isLocked, let part = going.part else { return nil }
        return { remove(part) }
    }

    private var decision: some View {
        HStack(spacing: -1) {
            ForEach(SubmitModel.Choice.allCases, id: \.self) { choice in
                DecisionButton(choice: choice, isOn: model.choice == choice) {
                    model.choose(choice)
                }
                .disabled(!model.canChoose(choice) || choice == .approve && about.wait != nil)
                .zIndex(model.choice == choice ? 1 : 0)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Decision")
    }

    private func approveWait(_ wait: SheetText.ApproveWait) -> some View {
        let (icon, colour) =
            switch wait.tone {
            case .failed: ("xmark.circle.fill", Look.failed)
            case .running: ("clock", Look.needsYou)
            case .waits: ("circle", SoftLook.second)
            }
        return SheetNote(icon: icon, colour: colour, title: wait.title, detail: wait.detail) {
            Button(wait.button) { see(wait.place) }
        }
    }

    // Why it isn't going on, with what you can do about it. What only keeps the button off is
    // beside that.
    @ViewBuilder private var trouble: some View {
        if let status = model.status, model.stop != nil || !model.remedies.isEmpty {
            SheetNote(
                icon: "exclamationmark.triangle", colour: Look.needsYou, title: status,
                detail: model.question.map { "\($0.author.login): \($0.body)" }
            ) {
                ForEach(model.remedies, id: \.self) { remedy in
                    Button(remedy.title) { model.run(remedy, click: UserClick()) }
                }
            }
        }
    }

    private var summary: some View {
        TextEditor(text: $model.summary)
            .look(.name)
            .lineSpacing(3)
            .scrollContentBackground(.hidden)
            .padding(.horizontal, 5)
            .padding(.vertical, 8)
            .frame(minHeight: 62, maxHeight: 200)
            .fixedSize(horizontal: false, vertical: true)
            .overlay(alignment: .topLeading) {
                if model.summary.isEmpty {
                    Text("Summary").look(.name, SoftLook.faint)
                        .padding(.horizontal, 10).padding(.vertical, 8)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .sheetField()
            .accessibilityLabel("Summary")
    }

    private var reviewers: some View {
        VStack(alignment: .leading, spacing: 8) {
            Hairline(colour: Look.rowLine)
            ForEach(model.reviewers, id: \.self) { reviewer in
                Toggle("Request review from \(reviewer.login)", isOn: asks(reviewer))
                    .toggleStyle(
                        BifrostCheckboxStyle(metrics: SheetLook.style.metrics, keyboardFocus: true))
            }
        }
        .padding(.bottom, 8)
    }

    private func asks(_ reviewer: AskedReviewer) -> Binding<Bool> {
        Binding(
            get: { model.asks(reviewer) }, set: { model.ask(reviewer, $0) })
    }
}

// The plain style fades a button that's off once more, and then you can't read it.
private struct AsDrawn: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

// One of the three, joined to the next.
private struct DecisionButton: View {
    let choice: SubmitModel.Choice
    let isOn: Bool
    let choose: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @State private var isPointed = false

    var body: some View {
        Button(action: choose) {
            HStack(spacing: 7) {
                ButtonIcon(icon: icon, size: 14).foregroundStyle(colour.color)
                    .opacity(isEnabled ? 1 : 0.5)
                Text(title)
                    .look(
                        .name,
                        isOn ? SoftLook.strong : isEnabled ? SoftLook.text : SoftLook.faint,
                        .medium)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 36)
            .background(
                isOn
                    ? Look.selected.color
                    : isPointed && isEnabled ? SoftLook.raised.color : .clear)
            .overlay { Rectangle().strokeBorder((isOn ? Look.accent : Look.controlEdge).color) }
            .contentShape(Rectangle())
        }
        .buttonStyle(AsDrawn())
        .onHover { isPointed = $0 }
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var title: String {
        switch choice {
        case .comment: "Comment"
        case .approve: "Approve"
        case .requestChanges: "Request changes"
        }
    }

    private var icon: IconName {
        switch choice {
        case .comment: .messageSquare
        case .approve: .check
        case .requestChanges: .x
        }
    }

    private var colour: TokenColour {
        switch choice {
        case .comment: SoftLook.second
        case .approve: Look.passed
        case .requestChanges: Look.failed
        }
    }
}
