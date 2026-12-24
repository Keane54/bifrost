// The page of a fix, and the lines that lead to it (docs/behaviour/review-window.md, "A fix").
// Every rule is in ReviewFixes.
import AppKit
import BifrostFoundation
import BifrostLook
import BifrostReviews
import BifrostSessions
import SwiftUI

// MARK: - Where its reason is

// Under a conversation, a comment or the checks. Without a fix there's nothing here.
struct FixRow: View {
    let item: NodeID
    let page: ReviewPage

    var body: some View {
        if let fix = page.fixes.fix(for: item) { FixLine(fix: fix, page: page) }
    }
}

private struct FixLine: View {
    let fix: ReviewFixes.Fix
    let page: ReviewPage

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: WritingLook.space) {
            Text(FixText.state(fix, isInDraft: page.fixes.isInDraft(fix)))
                .look(.name, Look.second)
            Text(verbatim: FixText.name(fix.change.message)).look(.name).lineLimit(1)
            Button("View fix") { page.fixes.open(fix.id) }.buttonStyle(SheetButton(small: true))
        }
    }
}

// MARK: - The page

// The page that's open, whatever it's about.
struct PageOver: View {
    let page: ReviewPage

    var body: some View {
        if page.steps.isOpen {
            CommitView(page: page)
        } else if page.merge.isOpen {
            MergeView(page: page)
        } else {
            FixView(page: page)
        }
    }
}

struct FixView: View {
    let page: ReviewPage
    // What the question is about. It stays while the sheet goes, so that never shows another one.
    @State private var asked: SentPush?
    @State private var isAsking = false
    private var fixes: ReviewFixes { page.fixes }

    var body: some View {
        if fixes.isOpen {
            VStack(alignment: .leading, spacing: 0) {
                PageBar(back: page.section.title) {
                    fixes.close()
                } actions: {
                    if let fix = fixes.open {
                        FixActions(fix: fix, page: page) {
                            asked = fixes.current?.push
                            isAsking = asked != nil
                        }
                    }
                }
                PageColumns {
                    if let fix = fixes.open {
                        FixReason(fix: fix, page: page)
                        FixNotes(page: page)
                        FixMessage(page: page)
                    }
                    FixStatus(page: page)
                } code: {
                    code
                }
            }
            .look(.name)
            .background(Look.page.color)
            .sheet(isPresented: asks) {
                if let fix = fixes.open, let asked {
                    PushFixSheet(fix: fix, push: asked, page: page) { isAsking = false }
                }
            }
            // One that closed by itself doesn't come back by itself.
            .onChange(of: asks.wrappedValue) { _, asks in if !asks { isAsking = false } }
        } else {
            EmptyPage()
        }
    }

    // It goes by itself once the fix would be another commit, or can't be pushed any more.
    private var asks: Binding<Bool> {
        Binding(
            get: { isAsking && asked.map(fixes.canApply) == true },
            set: { if !$0 { isAsking = false } })
    }

    @ViewBuilder private var code: some View {
        if fixes.drawn != nil {
            CommitCodeView(code: fixes.code, page: page)
        } else if fixes.problem == nil {
            DiffNote(text: "Loading fix\u{2026}")
        }
    }
}

// Why it's there: what was said, or which checks failed, and what the agent says about it.
private struct FixReason: View {
    let fix: ReviewFixes.Fix
    let page: ReviewPage

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: fix.card.summary).look(.heading, Look.strong).textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 8) {
                Text(FixText.files(fix.change.stat.files)).look(.name, Look.second)
                SizeText(added: fix.change.stat.added, removed: fix.change.stat.removed)
                    .font(SheetLook.font(.name))
            }
            if let reason = FixText.reason(fix) {
                Text(written: reason).look(.prose, Look.second).textSelection(.enabled)
            }
            if let note = fix.card.note { Text(note).look(.note, Look.second) }
            if let left = fix.card.leftOut { Text(left).look(.note, Look.needsYou) }
        }
        if fix.card.isCI, !failed.isEmpty {
            PagePart("Failed checks") {
                ForEach(failed, id: \.self) { name in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(Look.failed.color).accessibilityHidden(true)
                        Text(verbatim: name).look(.name)
                    }
                }
            }
        }
        // All of each, as an answer is about the newest you've seen there.
        let answers = page.fixes.answers(to: fix)
        ForEach(answers, id: \.conversation) { answer in
            if let thread = page.writing.thread(answer.conversation) { said(thread, answer) }
        }
        if answers.isEmpty, let quote = fix.card.quote {
            PagePart("Answers") {
                VStack(alignment: .leading, spacing: 2) {
                    if let author = fix.card.author {
                        Text(author).look(.name, Look.text, .semibold)
                    }
                    Text(written: quote).look(.prose).textSelection(.enabled)
                }
                .quoted()
            }
        }
    }

    private var failed: [String] {
        let checks = page.facts.head?.value?.read.checks
        return (checks?.failedJobs ?? []).map { withoutHiddenCharacters($0.name) }
    }

    @ViewBuilder
    private func said(_ thread: FullThread, _ answer: ReviewFixes.Answer) -> some View {
        let talk = PRText.talk(thread)
        PagePart("Answers") {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(talk.said) { said in
                    SaidView(said: said, page: page)
                }
                if talk.isPart {
                    Text("There\u{2019}s more on GitHub").look(.second, Look.second)
                }
            }
            .quoted()
        }
        if !fix.isUnused {
            PagePart("Reply") {
                if let text = answer.text {
                    Text(written: text).look(.prose).textSelection(.enabled)
                }
                Text(FixText.reply(answer)).look(.second, Look.second)
            }
        }
    }
}

private struct FixMessage: View {
    let page: ReviewPage
    private var fixes: ReviewFixes { page.fixes }

    var body: some View {
        PagePart("Commit message") {
            if fixes.typedMessage == nil {
                Text(verbatim: fixes.message).look(.name).textSelection(.enabled)
                Button("Edit") { fixes.editMessage() }
                    .buttonStyle(SheetButton(small: true))
                    .disabled(!fixes.canEditMessage)
            } else {
                if let now = fixes.messageAboveBox {
                    Text("The commit\u{2019}s message now").look(.second, Look.second)
                    Text(verbatim: now).look(.name).textSelection(.enabled)
                }
                // An open box can be asked to take the focus again, and then it has to hear of it.
                let _ = fixes.focus
                WritingField(
                    text: { fixes.typedMessage ?? "" }, wantsFocus: { fixes.focus == .message },
                    label: "Commit message", type: { fixes.type(message: $0) },
                    finish: save, close: leave, tookFocus: { fixes.tookFocus(.message) }
                )
                .background(WritingLook.box)
                HStack(spacing: 8) {
                    Button("Save message", action: save)
                        .disabled(
                            fixes.isSaving
                                || fixes.typedMessage?.allSatisfy(\.isWhitespace) != false
                        )
                        .help("Save message (\u{2318}\u{21a9})")
                    Button("Cancel") {
                        fixes.cancelMessage()
                        page.focusCode()
                    }
                }
                .buttonStyle(SheetButton(small: true))
                if let problem = fixes.messageProblem { Text(problem).look(.name, Look.failed) }
            }
        }
    }

    private func leave() {
        fixes.leaveMessage()
        page.focusCode()
    }

    private func save() {
        fixes.saveMessage()
        page.focusCode()
    }
}

// What you'd like the agent to change, once you've pressed Revise.
private struct FixNotes: View {
    let page: ReviewPage
    private var fixes: ReviewFixes { page.fixes }

    var body: some View {
        if fixes.notes != nil {
            PagePart(ProposalTexts.askPlaceholder) {
                let _ = fixes.focus
                WritingField(
                    text: { fixes.notes ?? "" }, wantsFocus: { fixes.focus == .notes },
                    label: ProposalTexts.askPlaceholder, type: { fixes.type(notes: $0) },
                    finish: send, close: { page.focusCode() },
                    tookFocus: { fixes.tookFocus(.notes) }
                )
                .background(WritingLook.box)
                HStack(spacing: 8) {
                    Button("Send to agent", action: send)
                        .disabled(fixes.notes?.allSatisfy(\.isWhitespace) != false)
                    Button("Cancel") {
                        fixes.cancelNotes()
                        page.focusCode()
                    }
                }
                .buttonStyle(SheetButton(small: true))
            }
        }
    }

    private func send() { Task { await fixes.sendNotes() } }
}

// What stops it, or else what it's doing or what it's on top of.
private struct FixStatus: View {
    let page: ReviewPage
    private var fixes: ReviewFixes { page.fixes }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let problem = fixes.problem {
                SheetNote(
                    icon: "exclamationmark.triangle", colour: Look.needsYou,
                    title: FixText.problem(problem)
                ) {
                    switch problem {
                    case .newCommit(let commit):
                        if let pr = page.pr, let url = FixText.url(commit, in: pr) {
                            Link("View commit", destination: url)
                        }
                    case .notRead: Button("Try again") { fixes.tryAgain() }
                    case .gone: EmptyView()
                    }
                }
            }
            if let fix = fixes.open {
                if let line = standing(fix) {
                    Text(line).look(.second, Look.second).help(fix.card.agentChecks?.tip ?? "")
                }
                ForEach(lines(fix), id: \.self) { Text($0).look(.note, Look.second) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // "On top of 8ac41f7. Agent checks: not run"
    private func standing(_ fix: ReviewFixes.Fix) -> String? {
        let top = fixes.current.map { "On top of \($0.push.from.short)." }
        let checks = fix.card.agentChecks.map { "\(ProposalTexts.agentChecks): \($0.text)" }
        let parts = [top, checks].compactMap(\.self)
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }

    private func lines(_ fix: ReviewFixes.Fix) -> [String] {
        let comments = fixes.comments(of: fix)
        let others = fixes.others(than: fix)
        let joined = others > 0 ? [FixText.joins(others)] : []
        if fixes.isInDraft(fix) { return [FixText.isIn(comments: comments)] + joined }
        if fix.isUnused { return [fix.card.phase.text ?? FixText.isUnused] }
        if let text = fix.card.phase.text { return [text] }
        guard fixes.current != nil else { return [] }
        guard fixes.hasConversations else { return [FixText.readsFirst] }
        return [FixText.adds(comments: comments)] + joined
    }
}

private struct FixActions: View {
    let fix: ReviewFixes.Fix
    let page: ReviewPage
    // Asks before it's pushed.
    let push: () -> Void
    private var fixes: ReviewFixes { page.fixes }

    var body: some View {
        let actions = fix.card.actions
        if fixes.isInDraft(fix) {
            Button("Remove from draft") { fixes.takeOut() }.disabled(!fixes.canTakeOut)
        } else {
            if actions.contains(.handleMyself) || actions.contains(.clear) {
                Button(ProposalTexts.discard) { Task { await fixes.discard() } }
                    .help(FixText.discards(fix, isShared: fixes.isShared(fix)))
            }
            if actions.contains(.bringBack) {
                Button(ProposalTexts.bringBack) { Task { await fixes.bringBack() } }
            }
            if actions.contains(.redo) {
                Button(ProposalTexts.redoIt) { Task { await fixes.redo() } }
                    .disabled(!fixes.can(.redo)).help(help("Makes it again on the newest commit"))
            }
            if actions.contains(.askForChanges), fixes.notes == nil {
                Button(ProposalTexts.askForChanges) { fixes.revise() }
                    .disabled(!fixes.can(.askForChanges)).help(help(""))
            }
            if actions.contains(.apply) {
                Button("Add to draft") { fixes.addToDraft() }
                    .disabled(!fixes.canAdd)
                    .help(addHelp)
                Button("\(ProposalTexts.applyAndPush)\u{2026}", action: push)
                    .buttonStyle(SheetButton(main: true))
                    .disabled(!fixes.canApply)
                    .help(help(fixes.typedMessage == nil ? "" : FixText.savesFirst))
            }
        }
    }

    private var addHelp: String {
        if !page.links.sendsFixes { return FixText.isTurnedOff }
        if fixes.typedMessage != nil { return FixText.savesFirst }
        return fixes.hasConversations ? "" : FixText.readsFirst
    }

    private func help(_ text: String) -> String {
        page.links.sendsFixes ? text : FixText.isTurnedOff
    }
}

// MARK: - Before it's pushed

// What goes, on which branch and as whom, with what stays here beside it. Push is the same Apply as
// in the Proposals panel, with all of its own checks.
struct PushFixSheet: View {
    let fix: ReviewFixes.Fix
    let push: SentPush
    let page: ReviewPage
    let close: () -> Void
    private var fixes: ReviewFixes { page.fixes }
    private var going: [SheetText.Going] { fixes.going(with: fix) }

    var body: some View {
        // The names on the screen, as they can be others by the time it goes.
        let asked = fixes.asked(with: fix)
        PushSheet(
            title: "Push this fix?", facts: facts, going: going,
            button: going.isEmpty ? "Push" : "Push and reply", canPush: fixes.canApply(push),
            page: page,
            push: {
                close()
                Task { await fixes.apply(push, asking: asked, click: UserClick()) }
            }, close: close)
    }

    private var facts: [SheetFacts.Fact] {
        let branch = page.facts.head?.value?.read.headRef ?? "the branch"
        let checks = fix.card.agentChecks.map {
            SheetFacts.Fact(label: ProposalTexts.agentChecks, value: $0.text)
        }
        return [
            SheetFacts.Fact(label: "Commit", value: push.message),
            SheetFacts.Fact(
                label: "Branch",
                value: "\(withoutHiddenCharacters(branch)), on top of \(push.from.short)"),
            SheetFacts.Fact(label: "Files", value: SheetText.files(push.paths) ?? "None"),
        ] + [checks].compactMap(\.self)
    }
}

struct PushSheet: View {
    let title: String
    let facts: [SheetFacts.Fact]
    var going: [SheetText.Going] = []
    let button: String
    let canPush: Bool
    let page: ReviewPage
    let push: () -> Void
    let close: () -> Void

    var body: some View {
        SheetFrame(title: title, width: SheetLook.wide) {
            Text(verbatim: page.pr.map { "\($0.repo.name) #\($0.number)" } ?? "")
        } accessory: {
            EmptyView()
        } content: {
            SheetSides(account: page.list.account ?? "you", stays: stays, open: nil) {
                SheetFacts(facts: facts).padding(.bottom, 12)
                ForEach(going) { GoingRow(going: $0) }
                Hairline(colour: Look.rowLine)
                Text(SheetText.checksAgain).look(.second, Look.second).padding(.top, 9)
            }
        } foot: {
            Spacer(minLength: 0)
            Button("Cancel", action: close).buttonStyle(SheetButton())
                .keyboardShortcut(.cancelAction)
            Button(button, action: push).buttonStyle(SheetButton(main: true)).disabled(!canPush)
        }
    }

    private var stays: [SheetText.Staying] {
        SheetText.staying(
            page.writing.draft, notes: page.notes.all, findings: page.findings.open,
            thread: page.writing.thread)
    }
}
