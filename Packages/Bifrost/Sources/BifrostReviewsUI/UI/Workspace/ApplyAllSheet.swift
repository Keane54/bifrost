// The sheet of Apply all (docs/behaviour/review-window.md, "Apply all"): what's ready on the left,
// and everything about the one you're at beside it. What it lists and sends is all in
// ApplyAllModel.
import AppKit
import BifrostFoundation
import BifrostLook
import BifrostReviews
import SwiftUI

struct ApplyAllSheet: View {
    let model: ApplyAllModel
    let page: ReviewPage
    // With an item it's the one to go to on the page.
    let close: (CardID?) -> Void

    var body: some View {
        let rows = model.rows
        let count = rows.count(where: \.isTicked)
        SheetFrame(title: ApplyAllText.title, width: SheetLook.wide) {
            Text(verbatim: about)
        } accessory: {
            EmptyView()
        } content: {
            HStack(alignment: .top, spacing: 0) {
                ItemList(rows: rows, model: model)
                    .frame(width: SheetLook.list)
                    .background(SoftLook.page.color)
                    .overlay(alignment: .trailing) { Look.hairline.color.frame(width: 1) }
                if let row = rows.first(where: { $0.id == model.selected }) ?? rows.first {
                    VStack(spacing: 0) {
                        ItemDetails(
                            row: row, together: model.together(row, in: rows), model: model,
                            page: page
                        ) { close(row.id) }
                        if model.talks(about: row.card) { TalkPart(card: row.card, model: model) }
                    }
                    // Another one starts at its top, with nothing unfolded.
                    .id(row.id)
                }
            }
            // The same whatever is picked, so nothing moves under the pointer.
            .frame(idealHeight: SheetLook.listHeight, maxHeight: .infinity)
        } foot: {
            Text(foot(rows, count: count)).lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 12)
            Button(rows.contains(where: \.state.isEnded) ? "Close" : "Cancel") { close(nil) }
                .buttonStyle(SheetButton())
                .keyboardShortcut(.cancelAction)
            Button(model.isApplying ? ApplyAllText.applying : ApplyAllText.apply(count)) {
                model.apply(click: UserClick())
            }
            .buttonStyle(SheetButton(main: true))
            .disabled(!model.canApply || count == 0)
            .help("\u{2318}\u{21a9}")
        }
        .task { await model.readPatches() }
    }

    private var about: String {
        "\(model.pr.repo.name) #\(model.pr.number) \(page.row?.title ?? "")"
    }

    // How it went, or else who hears of it.
    private func foot(_ rows: [ApplyAllModel.Row], count: Int) -> String {
        let failed = rows.count(where: \.state.isFailed)
        if failed > 0, !model.isApplying {
            return ApplyAllText.ended(
                applied: rows.count(where: \.state.isApplied), failed: failed)
        }
        return count == 0 ? "" : ApplyAllText.asks(model.asked(rows)) ?? ""
    }
}

extension ApplyAllState {
    fileprivate var isEnded: Bool { isApplied || isFailed || self == .applying }

    fileprivate var colour: TokenColour {
        switch self {
        case .ready, .waits, .removed: SoftLook.second
        case .changed: Look.needsYou
        case .applying, .working: Look.agent
        case .applied: Look.passed
        case .failed: Look.failed
        }
    }
}

// MARK: - The list

private struct ItemList: View {
    let rows: [ApplyAllModel.Row]
    let model: ApplyAllModel

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(rows) { row in
                        ItemRow(row: row, isSelected: row.id == model.selected, model: model)
                        Hairline(colour: Look.rowLine)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: model.selected) {
                if let id = model.selected { scroll.scrollTo(id) }
            }
        }
        .background {
            ListKeys { key in
                switch key {
                case .up: model.step(-1)
                case .down: model.step(1)
                case .tick: model.toggleSelected()
                case .apply: model.apply(click: UserClick())
                }
            }
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(ApplyAllText.title)
    }
}

private struct ItemRow: View {
    let row: ApplyAllModel.Row
    let isSelected: Bool
    let model: ApplyAllModel

    var body: some View {
        let title = ApplyAllText.title(row.card)
        HStack(alignment: .top, spacing: 11) {
            tick(title).frame(width: 14, height: 18)
            Button {
                model.select(row.id)
            } label: {
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: title).look(.name, SoftLook.strong, .semibold)
                    if let state = ApplyAllText.state(row.state) {
                        Text(state).look(.name, row.state.colour, .medium)
                    } else {
                        Text(verbatim: model.place(row.card)).look(.name, SoftLook.second)
                            .truncationMode(.middle)
                    }
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            // What can't go stays readable, and the box beside it is what's grey.
            .opacity(isOff && !isSelected ? 0.6 : 1)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(isSelected ? SoftLook.raised.color : .clear)
        .overlay(alignment: .leading) {
            if isSelected {
                Look.accent.color.frame(width: Look.stripe).accessibilityHidden(true)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { model.select(row.id) }
        .id(row.id)
    }

    private var isOff: Bool {
        switch row.state {
        case .waits, .removed: true
        default: false
        }
    }

    @ViewBuilder private func tick(_ title: String) -> some View {
        switch row.state {
        case .applying: StateIcon(state: .running, size: 14)
        case .working: AgentIcon(icon: .running, size: 14)
        case .applied: StateIcon(state: .passed, size: 14)
        default:
            Toggle(isOn: Binding(get: { row.isTicked }, set: { _ in model.toggle(row) })) {
                EmptyView()
            }
            .toggleStyle(BifrostCheckboxStyle(metrics: SheetLook.style.metrics))
            .disabled(row.group.isEmpty)
            .accessibilityLabel(title)
        }
    }
}

// The keys of the list, which has the focus from the start. Cmd+Return is here too, wherever the
// focus is, as a text box has that one for itself and it mustn't apply anything from in there.
private struct ListKeys: NSViewRepresentable {
    let press: (ApplyAllKeysView.Key) -> Void

    func makeNSView(context: Context) -> ApplyAllKeysView { ApplyAllKeysView() }
    func updateNSView(_ view: ApplyAllKeysView, context: Context) {
        view.press = press
        // A text box that had the focus is only gone after this.
        Task { view.takeBack() }
    }
}

final class ApplyAllKeysView: NSView {
    enum Key { case up, down, tick, apply }
    var press: (Key) -> Void = { _ in }

    override var acceptsFirstResponder: Bool { true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.initialFirstResponder = self
        window?.makeFirstResponder(self)
    }

    // Once a box you typed in has closed, the keys are the list's again.
    func takeBack() {
        if let window, window.firstResponder === window { window.makeFirstResponder(self) }
    }

    override func keyDown(with event: NSEvent) {
        let isPlain = event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift])
        switch (event.specialKey, event.charactersIgnoringModifiers) {
        case (.upArrow?, _) where isPlain: press(.up)
        case (.downArrow?, _) where isPlain: press(.down)
        case (_, " ") where isPlain: if !event.isARepeat { press(.tick) }
        default: super.keyDown(with: event)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard flags == .command, event.specialKey == .carriageReturn,
            !(window?.firstResponder is NSText)
        else { return super.performKeyEquivalent(with: event) }
        if !event.isARepeat { press(.apply) }
        return true
    }
}

// MARK: - The one you're at

private struct ItemDetails: View {
    let row: ApplyAllModel.Row
    let together: [ProposalCard]
    let model: ApplyAllModel
    let page: ReviewPage
    let view: () -> Void
    private var card: ProposalCard { row.card }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                head
                if let reason {
                    Text(written: reason).look(.prose).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                }
                ForEach(notes, id: \.text) { note in
                    Text(verbatim: note.text).look(.note, note.colour).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 6)
                }
                AskedPart(card: card, page: page)
                if card.asks {
                    ItemPart(ApplyAllText.question) { Boxed { Prose(card.summary) } }
                }
                if case .change(let change)? = card.ask {
                    ChangePart(change: change, card: card, model: model)
                }
                if case .ticket(let edit)? = card.ask, let texts = edit.texts {
                    ItemPart(edit.key, by: .agent) {
                        TicketText(id: card.id, texts: texts, page: page)
                            .border(Look.agent.opacity(0.27).color)
                    }
                }
                reply
                if !card.asks {
                    Text(ApplyAllText.does(together)).look(.note, SoftLook.second)
                        .padding(.top, 10)
                }
            }
            .padding(EdgeInsets(top: 13, leading: SheetLook.side, bottom: 18, trailing: 20))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    // Not while it's the agent's last answer, right under this.
    private var reason: String? {
        let reason = row.question?.line ?? (card.isCI ? card.summary : nil)
        return model.said(about: card).last?.text == reason ? nil : reason
    }

    private var head: some View {
        HStack(spacing: 10) {
            Text(verbatim: ApplyAllText.title(card)).look(.heading, SoftLook.strong)
                .layoutPriority(1)
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: model.place(card)).look(.name, SoftLook.second).truncationMode(.middle)
            if let state = ApplyAllText.state(row.state) {
                Text(state).look(.name, row.state.colour, .medium).layoutPriority(1)
            }
            Spacer(minLength: 0)
            if row.state != .removed {
                Button("View", action: view).buttonStyle(SheetButton(small: true))
            }
        }
        .lineLimit(1)
    }

    // How it went or why it can't go, and what to look at before it does.
    private var notes: [(text: String, colour: TokenColour)] {
        let colour: TokenColour =
            switch row.state {
            case .failed: Look.failed
            case .applied, .applying: SoftLook.second
            default: Look.needsYou
            }
        let state: String? =
            switch row.state {
            case .applied(let text), .failed(let text): text
            case .applying, .working, .removed: nil
            default: card.phase.text
            }
        return [
            state.map { ($0, colour) }, card.leftOut.map { ($0, Look.needsYou) },
            card.note.map { ($0, Look.needsYou) }, card.reading.map { ($0, SoftLook.second) },
        ].compactMap(\.self)
    }

    // As GitHub gets it.
    @ViewBuilder private var reply: some View {
        switch card.ask {
        case .reply?, .ticket?:
            if model.isEditing(card) {
                ReplyEditor(card: card, model: model)
            } else {
                replyPart(page.questions.posted(card.ask?.reply ?? "", card))
            }
        case .change?:
            if let fix = ReadyFix(card), let item = card.id.item,
                let going = page.fixes.going(with: fix).first(where: { $0.id == item.text })
            {
                ItemPart(ApplyAllText.reply) {
                    Boxed {
                        VStack(alignment: .leading, spacing: 4) {
                            Prose(going.text ?? FixText.fixedBy)
                            Text(FixText.namesCommit).look(.note, SoftLook.second)
                        }
                    }
                }
            }
        case .question?, .choices?, nil: EmptyView()
        }
    }

    private func replyPart(_ text: String) -> some View {
        ItemPart(ApplyAllText.reply, by: card.isEdited ? .edited : .agent) {
            Boxed(isAgent: true) { Prose(text) }
        } button: {
            if card.phase.isSettled {
                EmptyView()
            } else {
                Button("Edit") { model.edit(card) }.buttonStyle(SheetButton(small: true))
                    .disabled(!model.canEdit(card))
            }
        }
    }
}

// A part of it, with its name over it.
private struct ItemPart<Content: View, Buttons: View>: View {
    let title: String
    let author: DraftAuthor?
    let content: Content
    let button: Buttons

    init(
        _ title: String, by author: DraftAuthor? = nil, @ViewBuilder content: () -> Content,
        @ViewBuilder button: () -> Buttons = { EmptyView() }
    ) {
        self.title = title
        self.author = author
        self.content = content()
        self.button = button()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(title).look(.second, SoftLook.second, .semibold)
                    .accessibilityAddTraits(.isHeader)
                if let author { AuthorTag(author: author) }
                Spacer(minLength: 0)
                button
            }
            content
        }
        .padding(.top, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct Boxed<Content: View>: View {
    var isAgent = false
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isAgent ? Look.agent.opacity(0.06).color : SoftLook.page.color)
            .border(isAgent ? Look.agent.opacity(0.27).color : Look.hairline.color)
    }
}

// Your words in the place of the agent's. They're saved as you type, and only count once you press
// Save.
private struct ReplyEditor: View {
    let card: ProposalCard
    let model: ApplyAllModel

    var body: some View {
        let _ = model.focus
        ItemPart(ApplyAllText.reply) {
            VStack(alignment: .leading, spacing: 8) {
                WritingField(
                    text: { model.reply(card) }, wantsFocus: { model.focus == .reply(card.id) },
                    label: ApplyAllText.reply, type: { model.type(reply: $0, card) },
                    finish: { model.save(card) }, close: { model.cancelEdit(card) },
                    tookFocus: { model.tookFocus(.reply(card.id)) }
                )
                .background(WritingLook.box)
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    Button("Cancel") { model.cancelEdit(card) }
                        .buttonStyle(SheetButton(small: true))
                    Button("Save") { model.save(card) }
                        .buttonStyle(SheetButton(main: true, small: true))
                        .disabled(!model.canSave(card))
                }
            }
        }
    }
}

// What you and the agent have said about it, under it whatever is scrolled, with the box for more.
private struct TalkPart: View {
    let card: ProposalCard
    let model: ApplyAllModel

    var body: some View {
        let said = model.said(about: card)
        let isWorking = card.phase == .reworking || card.phase == .working
        VStack(alignment: .leading, spacing: 10) {
            if !said.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(said.enumerated(), id: \.offset) { _, said in
                            VStack(alignment: .leading, spacing: 1) {
                                Text((said.isAgent ? DraftAuthor.agent : .you).rawValue)
                                    .look(
                                        .second, said.isAgent ? Look.agent : SoftLook.second,
                                        .semibold)
                                Text(written: said.text).look(.prose).textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        if isWorking {
                            HStack(spacing: 6) {
                                AgentIcon(icon: .running, size: 14)
                                Text("Working").look(.note, Look.agent)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                // The newest one is what you look for.
                .defaultScrollAnchor(.bottom)
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 170)
                .fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .bottom, spacing: 8) {
                box
                Button(ProposalTexts.send) { model.send(card) }
                    .buttonStyle(SheetButton())
                    .disabled(!model.canSend(card))
            }
        }
        .padding(EdgeInsets(top: 12, leading: SheetLook.side, bottom: 12, trailing: 20))
        .overlay(alignment: .top) { Hairline() }
    }

    @ViewBuilder private var box: some View {
        if model.canType(card) {
            // It takes the width that Send leaves, and a long text scrolls in it.
            ScrollView {
                WritingField(
                    text: { model.notes(card) }, wantsFocus: { false },
                    label: ApplyAllText.askOrChange, leastHeight: 0,
                    type: { model.type(notes: $0, card) },
                    finish: { model.send(card) }, close: {}, tookFocus: {})
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxWidth: .infinity, maxHeight: 120)
            .fixedSize(horizontal: false, vertical: true)
            .background(WritingLook.box)
            .overlay(alignment: .topLeading) {
                if model.notes(card).isEmpty { placeholder }
            }
        } else {
            placeholder.frame(maxWidth: .infinity, alignment: .leading)
                .border(Look.hairline.color)
        }
    }

    private var placeholder: some View {
        Text(ApplyAllText.askOrChange).font(WritingLook.code).foregroundStyle(SoftLook.faint.color)
            .padding(.horizontal, WritingLook.inset.width)
            .padding(.vertical, WritingLook.inset.height)
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

// What was said that it answers, and the code that's about. The agent's copy of the comment stands
// in while the conversations aren't there, and that can be cut off.
private struct AskedPart: View {
    let card: ProposalCard
    let page: ReviewPage

    var body: some View {
        if let item = card.id.item, let full = page.writing.thread(item) {
            let talk = PRText.talk(full)
            let code = HunkLine.of(full)
            ItemPart(talk.said.count > 1 ? ApplyAllText.conversation : ApplyAllText.comment) {
                VStack(alignment: .leading, spacing: 0) {
                    HunkView(lines: code)
                    if !code.isEmpty { HairLine() }
                    ForEach(talk.said) { said in
                        if said.id != talk.said.first?.id { Hairline(colour: Look.rowLine) }
                        self.said(said)
                    }
                    if talk.isPart {
                        Text("There\u{2019}s more on GitHub").look(.note, SoftLook.second)
                            .padding(.horizontal, 12).padding(.bottom, 10)
                    }
                }
                .background(SoftLook.page.color).border(Look.hairline.color)
            }
        } else if let said = comment {
            ItemPart(ApplyAllText.comment) {
                self.said(said).background(SoftLook.page.color).border(Look.hairline.color)
            }
        } else if let quote = card.quote {
            ItemPart(ApplyAllText.comment) {
                Boxed {
                    VStack(alignment: .leading, spacing: 5) {
                        if let author = card.author {
                            Text(verbatim: author).look(.name, SoftLook.strong, .semibold)
                        }
                        Prose(quote, hidesHints: true)
                    }
                }
            }
        }
    }

    private var comment: PRText.Talk.Said? {
        guard let item = card.id.item,
            let comment = page.facts.talk?.value?.request(of: item)?.comment
        else { return nil }
        return PRText.Talk.Said(
            id: comment.id.text, author: comment.author.login, at: comment.createdAt,
            typed: comment.body, isBot: comment.author.isBot)
    }

    private func said(_ said: PRText.Talk.Said) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Who(said: said, page: page)
                Age(at: said.at, page: page)
            }
            .font(SheetLook.font(.name)).lineLimit(1)
            Prose(said.typed, hidesHints: true)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - The change

private struct ChangePart: View {
    let change: HeldChange
    let card: ProposalCard
    let model: ApplyAllModel

    var body: some View {
        ItemPart(ApplyAllText.change) {
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: FixText.name(change.message)).look(.name)
                        .help(change.message)
                    if let checks = card.agentChecks {
                        Text("\(ProposalTexts.agentChecks): \(checks.text)")
                            .look(.note, SoftLook.second).help(checks.tip ?? "")
                    }
                }
                .textSelection(.enabled)
                switch model.patches[change.commit] {
                case .some(.some(let patch)):
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(patch.files) { PatchFileView(file: $0) }
                    }
                // The card says why there's none.
                case .some(.none): EmptyView()
                case .none:
                    if card.phase == .ready { DiffNote(text: "Loading fix\u{2026}") }
                }
            }
        }
        .task(id: model.patch(of: change.commit)) { await model.draw(change.commit) }
    }
}

// The start of a long one shows, and the rest once you ask for it, so the reply under it is never
// far away.
private struct PatchFileView: View {
    let file: ShownPatch.File
    @State private var showsAll = false

    private static let most = 60
    // One for each line, or nil for the gap between two places.
    private struct Row: Identifiable {
        let id: Int
        let line: ShownPatch.Line?
    }

    var body: some View {
        let lines = file.hunks.enumerated().flatMap { index, hunk in
            (index == 0 ? [] : [ShownPatch.Line?.none]) + hunk.map(Optional.some)
        }
        let isLong = lines.count > Self.most + 10
        let shown = isLong && !showsAll ? lines.prefix(Self.most) : lines[...]
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                Text(verbatim: CodeText.visible(file.path)).look(.name, SoftLook.strong)
                    .truncationMode(.middle).help(file.path)
                ForEach(file.notes, id: \.self) { Text(verbatim: $0).look(.name, SoftLook.second) }
                SizeText(added: file.added, removed: file.removed)
                    .font(SheetLook.font(.name)).fixedSize()
            }
            .lineLimit(1)
            if !lines.isEmpty {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(shown.enumerated().map { Row(id: $0, line: $1) }) { row in
                        if let line = row.line {
                            SheetCodeLine(
                                kind: line.kind, number: line.number, text: line.text,
                                colours: line.colours, numbers: 40)
                        } else {
                            Hairline().padding(.vertical, 5)
                        }
                    }
                }
                .padding(.vertical, 3)
                .background(SoftLook.field.color)
                .border(Look.hairline.color)
            }
            if isLong {
                Button(showsAll ? "Show less" : ApplyAllText.showAll(lines.count)) {
                    showsAll.toggle()
                }
                .buttonStyle(QuietLink(isUnderlined: true))
            }
        }
    }
}
