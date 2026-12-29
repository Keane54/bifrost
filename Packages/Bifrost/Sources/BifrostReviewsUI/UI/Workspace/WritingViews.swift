// What you write and what's been said, as it stands in the code and in Feedback
// (docs/behaviour/review-window.md, "Writing"). Every size and colour is in WritingLook. Each view
// reads what it shows itself, as the code doesn't make it again when only its words change.
import AppKit
import BifrostFoundation
import BifrostLook
import BifrostReviews
import SwiftUI

extension View {
    // The type, the colour and the buttons of everything that's written here.
    func writingLook() -> some View {
        font(WritingLook.name).foregroundStyle(SoftLook.text.color)
            .buttonStyle(WritingLook.button).toggleStyle(TickStyle())
    }
}

// A line in small, about the thing it's under.
struct SmallText: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(verbatim: text).font(WritingLook.text(.second)).foregroundStyle(WritingLook.dim)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// Only you can see it.
struct PrivateMark: View {
    var text = AgentReviewText.isPrivate

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "lock").imageScale(.small).accessibilityHidden(true)
            Text(text)
        }
        .font(WritingLook.text(.second)).foregroundStyle(WritingLook.dim)
        .lineLimit(1).fixedSize()
    }
}

struct TickStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "checkmark").font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Look.accent.color)
                    .opacity(configuration.isOn ? 1 : 0)
                    .frame(width: 14, height: 14)
                    .border((configuration.isOn ? Look.accent : Look.controlEdge).color)
                configuration.label
            }
        }
        .buttonStyle(WordButtonStyle(colour: SoftLook.text))
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }
}

// MARK: - In the code

// One card between the lines. It starts where the code does, with a line at its left that says
// whose it is, and goes on to the right edge.
struct WritingCard: View {
    let id: String
    let page: ReviewPage
    @Environment(\.cardSpot) private var spot

    var body: some View {
        let id = WritingCardID(id)
        Group {
            switch id {
            case .note(let id): NoteView(id: id, page: page)
            case .privateNote(let id):
                PrivateNoteView(id: id, page: page, side: .code).inCard()
            case .conversation(let id): ConversationView(id: id, page: page)
            case .finding(let id): FindingView(id: id, page: page)
            case .refusal: RefusalView(page: page).inCard()
            case .explain(let id): ExplainCard(id: id, page: page).inCard()
            case nil: EmptyView()
            }
        }
        .writingLook()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SoftLook.sideBar.color)
        .overlay(alignment: .leading) {
            stripe(id).frame(width: Look.stripe).accessibilityHidden(true)
        }
        .padding(.leading, spot.column)
        .background(SoftLook.page.color)
        .overlay(alignment: .top) { if spot.hasTop { HairLine() } }
        .overlay(alignment: .bottom) { if spot.hasBottom { HairLine() } }
        // The line comes down from the lines above without a break. Side by side those can be
        // further to the right, so it goes along the top to get here.
        .overlay(alignment: .topLeading) {
            if let end = spot.stripe, mark(id) != nil {
                stripe(id)
                    .frame(width: end + Look.stripe - spot.column, height: Look.stripe)
                    .offset(x: spot.column).accessibilityHidden(true)
            }
        }
    }

    // How the lines it's about are marked, when they are.
    private func mark(_ id: WritingCardID?) -> LineMark? {
        switch id {
        case .note(let id): page.writing.isOpen(id) ? nil : .comment
        case .conversation: .comment
        case .finding(let id): page.findings.justDismissed == id ? nil : .agent
        case .privateNote, .explain, .refusal, nil: nil
        }
    }

    private func stripe(_ id: WritingCardID?) -> Color {
        if let mark = mark(id) { return Color(nsColor: CodeLook.stripe(mark)) }
        return switch id {
        case .note: Look.accent.color
        case .privateNote(let id):
            (page.notes.isOpen(id, in: .code) ? Look.accent : Look.controlEdge).color
        case .explain: Look.agent.color
        case .conversation, .finding, .refusal, nil: Look.controlEdge.color
        }
    }
}

extension View {
    func inCard() -> some View {
        padding(.leading, WritingLook.side).padding(.trailing, WritingLook.end)
            .padding(.top, 10).padding(.bottom, 11)
            .cardWidth()
    }

    // The card goes on to the edge in a wide window, and what you read in it doesn't.
    fileprivate func cardWidth() -> some View {
        frame(maxWidth: WritingLook.widest, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// The first line of a card, which is all of it while it's folded. A click on it folds the card or
// opens it, when it can.
struct CardLine<What: View>: View {
    var open: (() -> Void)?
    @ViewBuilder let what: What
    @State private var isPointedAt = false

    var body: some View {
        if let open {
            Button(action: open) { line.contentShape(.rect) }
                .buttonStyle(.plain)
                .onHover { isPointedAt = $0 }
        } else {
            line
        }
    }

    private var line: some View {
        HStack(spacing: 9) { what }
            .lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
            .padding(.leading, WritingLook.side).padding(.trailing, WritingLook.end)
            .cardWidth()
            .background((isPointedAt ? SoftLook.raised : SoftLook.band).color)
    }
}

// Which way a card goes when you click its first line.
struct CardArrow: View {
    let isOpen: Bool

    var body: some View {
        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
            .foregroundStyle(SoftLook.second.color)
            .rotationEffect(.degrees(isOpen ? 90 : 0))
            .frame(width: 12)
            .accessibilityHidden(true)
    }
}

private struct RefusalView: View {
    let page: ReviewPage

    var body: some View {
        if let refused = page.writing.refused {
            HStack(alignment: .firstTextBaseline, spacing: WritingLook.space) {
                Text(refused.why.message).font(WritingLook.text(.note))
                Spacer(minLength: 0)
                Button("Close") { page.writing.dismissRefusal() }
            }
        }
    }
}

// MARK: - A conversation

private struct ConversationView: View {
    let id: NodeID
    let page: ReviewPage
    private var writing: ReviewWriting { page.writing }

    var body: some View {
        if let thread = writing.thread(id) {
            let talk = PRText.talk(thread)
            let fix = page.fixes.fix(for: id)
            // What you're answering is there whole, with what's newest in it.
            let stays = writing.isAnswering(id) || writing.says[id] != nil
            let isOpen = stays || !page.talkFolds.isFolded(.inCode(id), usually: talk.isResolved)
            VStack(alignment: .leading, spacing: 0) {
                CardLine(open: stays ? nil : { page.talkFolds.fold(.inCode(id), isOpen) }) {
                    if !stays { CardArrow(isOpen: isOpen) }
                    head(talk, isOpen: isOpen)
                }
                .accessibilityLabel("Conversation, \(talk.place ?? "")")
                .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
                if isOpen {
                    HairLine()
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(talk.said) { CommentView(said: $0, page: page) }
                        if talk.isPart { SmallText("There\u{2019}s more on GitHub") }
                    }
                    .inCard()
                    if writing.hasAnswer(id) || fix != nil {
                        HairLine()
                        AnswerView(conversation: id, fix: fix, page: page, section: .files)
                            .inCard()
                    }
                }
            }
        }
    }

    @ViewBuilder private func head(_ talk: PRText.Talk, isOpen: Bool) -> some View {
        if talk.isResolved { StateIcon(state: .passed) }
        Text(verbatim: talk.place ?? "").font(WritingLook.text(.name, .semibold))
            .foregroundStyle(SoftLook.strong.color)
            .truncationMode(.middle).layoutPriority(1)
            .help(talk.path ?? "")
        if !isOpen, let first = talk.said.first {
            Text(verbatim: "\(first.author): \(PRText.line(first.text))")
                .foregroundStyle(SoftLook.second.color)
        }
        Spacer(minLength: 0)
        Group {
            if writing.isTicked(id) {
                Text("Resolves when you submit").foregroundStyle(Look.passed.color)
            } else if talk.isResolved {
                Text("Resolved")
            } else if talk.isOutdated {
                Text("Outdated")
            }
            if talk.said.count > 1 {
                Text("\(talk.said.count)\(talk.isPart ? "+" : "")").help("Comments")
            }
        }
        .foregroundStyle(SoftLook.second.color).fixedSize()
    }
}

// Who said it, when, and the words, which start under the name.
private struct CommentView: View {
    let said: PRText.Talk.Said
    let page: ReviewPage

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Who(said: said, page: page)
                Age(at: said.at, page: page)
            }
            .lineLimit(1)
            VStack(alignment: .leading, spacing: WritingLook.space) {
                Prose(said.typed, hidesHints: true)
                if let comment = NodeID(said.id) {
                    SentCommentView(id: comment, page: page, section: .files)
                }
            }
            // The initials and the space after them.
            .padding(.leading, 26)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// The foot of a conversation: your reply to it, and what else you can do about it. Reply is as wide
// as the box it opens.
struct AnswerView: View {
    let conversation: NodeID
    let fix: ReadyFix?
    let page: ReviewPage
    let section: ReviewSection
    // To its lines, where the button for that is here.
    var openFile: (() -> Void)?
    private var writing: ReviewWriting { page.writing }

    var body: some View {
        if let thread = writing.thread(conversation) {
            // Only the one you're answering reads your draft, as that changes with every letter.
            let answers = writing.answers
            let reply =
                answers.conversations.contains(conversation)
                ? writing.reply(in: conversation) : nil
            let isTicked = answers.ticked.contains(conversation)
            VStack(alignment: .leading, spacing: WritingLook.space) {
                if let reply {
                    DraftTextBody(
                        id: reply.id, text: reply.text, isFinished: reply.finished, page: page,
                        section: section, label: "Reply")
                    if writing.draft.lacksFix(reply) { SmallText(FixText.notIncluded) }
                }
                if let fix { FixLine(fix: fix, page: page) }
                HStack(spacing: WritingLook.space) {
                    if reply == nil, thread.viewerCanReply {
                        Button("Reply") { writing.reply(to: conversation) }
                            .buttonStyle(BoxButtonStyle())
                            .help(section == .files ? "Reply (R)" : "")
                    }
                    if writing.canResolve(conversation) || isTicked {
                        Button(isTicked ? "Keep open" : "Resolve") {
                            writing.resolve(conversation, !isTicked)
                        }
                        .disabled(answers.locked.contains(conversation))
                        .help(
                            isTicked
                                ? "Leaves the conversation open"
                                : "Resolves the conversation when you submit")
                    }
                    if let openFile { Button("Open file", action: openFile) }
                }
                if let says = writing.says[conversation] {
                    Text(says).font(WritingLook.text(.note))
                }
            }
            .writingLook()
        }
    }
}

// Looks like the box it opens.
private struct BoxButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration)
    }

    private struct Face: View {
        let configuration: Configuration
        @State private var isPointedAt = false

        var body: some View {
            configuration.label.foregroundStyle(SoftLook.second.color)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                .background(WritingLook.box)
                .border((isPointedAt ? Look.accentQuiet : Look.controlEdge).color)
                .contentShape(.rect)
                .onHover { isPointedAt = $0 }
        }
    }
}

// MARK: - A comment of yours

struct NoteView: View {
    let id: UUID
    let page: ReviewPage
    // In Feedback it's in a row that says where it is, and this takes you there.
    var isInFeedback = false
    // The text without the title that the row has.
    var shown: String?
    private var writing: ReviewWriting { page.writing }

    var body: some View {
        if let note = writing.note(id) {
            let author = page.findings.author(note)
            Group {
                if isInFeedback {
                    VStack(alignment: .leading, spacing: WritingLook.space) { about(note, author) }
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        CardLine { head(note, author) }
                        HairLine()
                        VStack(alignment: .leading, spacing: WritingLook.space) {
                            about(note, author)
                        }
                        .inCard()
                    }
                }
            }
            .writingLook()
        }
    }

    @ViewBuilder private func head(_ note: DraftNote, _ author: DraftAuthor) -> some View {
        Image(systemName: "pencil").fontWeight(.bold).foregroundStyle(SoftLook.second.color)
            .accessibilityHidden(true)
        Text(writing.hasBox(id) ? "Comment" : note.finished ? "Draft comment" : "Unfinished")
            .font(WritingLook.text(.name, .semibold)).foregroundStyle(SoftLook.strong.color)
            .layoutPriority(1)
        Text(WritingText.place(note.anchor.place)).foregroundStyle(SoftLook.second.color)
            .truncationMode(.middle).help(note.anchor.place.path)
        Spacer(minLength: 0)
        AuthorTag(author: author)
    }

    @ViewBuilder private func about(_ note: DraftNote, _ author: DraftAuthor) -> some View {
        let place = note.anchor.place
        let isPlaced = writing.isPlaced(note)
        if let saved = page.findings.saved(for: note), let standing = page.standing(saved) {
            SmallText(standing)
            RaisedLink(saved: saved, page: page)
        }
        if !isPlaced {
            Text(writing.hasMoved ? "Outdated" : "Written on \(note.anchor.commit.short)")
            Text(verbatim: note.anchor.text).font(WritingLook.code)
                .foregroundStyle(WritingLook.dim).textSelection(.enabled)
        }
        DraftTextBody(
            id: id, text: note.text, isFinished: note.finished, page: page,
            section: isInFeedback ? .feedback : .files, label: "Comment", author: author,
            suggests: place.side == .right, moves: !isPlaced && !isInFeedback,
            view: isInFeedback && isPlaced && page.isInCode(place)
                ? { _ = page.showInCode(place, .note(id)) } : nil,
            shown: shown)
    }
}

// The words of a comment or a reply of yours: a box while you write, and otherwise the text with
// what you can do about it.
struct DraftTextBody: View {
    let id: UUID
    let text: String
    let isFinished: Bool
    let page: ReviewPage
    // Where this one is. The other view has the same text and stays alive behind the one in front,
    // and there's only ever a box in that one.
    let section: ReviewSection
    let label: String
    // Of a comment, whose head or row says that and that it's a draft.
    var author: DraftAuthor?
    var suggests = false
    var moves = false
    // To its lines, for one that has the button here.
    var view: (() -> Void)?
    var shown: String?
    private var writing: ReviewWriting { page.writing }

    var body: some View {
        VStack(alignment: .leading, spacing: WritingLook.space) {
            if writing.hasBox(id), page.section == section { box } else { words }
        }
    }

    @ViewBuilder private var box: some View {
        // An open box can be asked to take the focus again, and then it has to hear of it.
        let _ = writing.focus
        WritingField(
            text: { writing.text(id) ?? "" }, wantsFocus: { writing.focus == id }, label: label,
            type: { writing.type(id, $0) }, finish: { writing.finish(id) },
            close: { writing.isChanging(id) ? writing.cancel(id) : writing.close(id) },
            tookFocus: { writing.tookFocus(id) }
        )
        .background(WritingLook.box)
        HStack(spacing: 7) {
            let isChanging = writing.isChanging(id)
            let finish = isChanging ? "Save" : "Add to draft"
            Button(finish) { writing.finish(id) }
                .disabled(text.allSatisfy(\.isWhitespace))
                .help("\(finish) (\u{2318}\u{21a9})")
            if isChanging {
                Button("Cancel") { writing.cancel(id) }.help("Undo your changes (Esc)")
            } else {
                Button("Close") { writing.close(id) }.help("Close and keep the text (Esc)")
            }
            if suggests {
                Button("Suggest a change") { writing.suggest(id) }
                    .help("Put the lines in the box for you to change")
            }
            Spacer(minLength: 0)
            remove
        }
        .padding(.top, 2)
        SmallText(WritingText.audience)
    }

    // Delete is for what's on GitHub.
    private var remove: some View { Button("Remove") { writing.delete(id) } }

    @ViewBuilder private var words: some View {
        // Only the head in the code says that one isn't finished.
        if author == nil || section == .feedback && !isFinished {
            HStack(spacing: 5) {
                Image(systemName: "pencil").fontWeight(.bold).accessibilityHidden(true)
                Text(isFinished ? "Draft \(label.lowercased())" : "Unfinished")
            }
            .font(WritingLook.text(.second)).foregroundStyle(WritingLook.dim)
        }
        Prose(shown ?? text)
        if writing.isLocked(id) {
            Text("Not fully sent").foregroundStyle(WritingLook.dim)
        } else {
            HStack(spacing: 7) {
                Button("Edit") {
                    if section == .feedback { page.talkFolds.fold(.draft(id), false) }
                    writing.edit(id)
                }
                if moves {
                    Button("Move to current line") { writing.moveHere(id) }
                        .disabled(!writing.canMoveHere)
                }
                remove
                if let view {
                    Spacer(minLength: 0)
                    Button("Open file", action: view)
                }
            }
        }
    }
}
