// What you write and what's been said, as it stands in the code and in Overview
// (docs/behaviour/review-window.md, "Writing"). Every size and colour is in WritingLook. Each view
// reads what it shows itself, as the code doesn't make it again when only its words change.
import AppKit
import BifrostFoundation
import BifrostLook
import BifrostReviews
import SwiftUI

@MainActor
enum WritingLook {
    static let style = PanelStyle(metrics: CanvasMetrics(interfaceScale: 100), transparency: 0)
    static let button = LookButtonStyle(style: style, small: true)
    // The one to press. A card has at most one.
    static let mainButton = LookButtonStyle(style: style, main: true, small: true)

    // What you type is in the font of the code. It's prose once it's a comment.
    static let font = Fonts.look(.code)
    static let proseFont = Fonts.look(.prose)
    static let codeFont = Fonts.look(.code)
    static let code = text(.code)
    static let name = text(.name)
    // Between the lines, on top of what the font asks for.
    static let leading = 4.0
    static let inset = NSSize(width: 10, height: 8)
    static let leastHeight = 64.0
    // A longer text in a card scrolls in itself. Two of them still fit a window.
    static let mostText = 240.0
    static let widest = 760.0
    static let space = 8.0
    static let padding = 12.0
    static let side = 14.0
    // Where everything in Files ends at the right.
    static let end = 12.0
    static let card = Look.sideBar.color
    static let box = Look.field.color
    static let dim = Look.second.color

    static func text(_ role: Look.Role, _ weight: NSFont.Weight? = nil) -> Font {
        style.font(role, weight: weight)
    }
}

extension View {
    // The type, the colour and the buttons of everything that's written here.
    func writingLook() -> some View {
        font(WritingLook.name).foregroundStyle(Look.text.color)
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
        .buttonStyle(WordButtonStyle(colour: Look.text))
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }
}

// MARK: - In the code

// One card between the lines. It goes from edge to edge, and what's in it starts where the code
// does, with a stripe that says whose it is.
struct WritingCard: View {
    let id: String
    let page: ReviewPage
    @Environment(\.cardSpot) private var spot

    var body: some View {
        let id = WritingCardID(id)
        Group {
            switch id {
            case .note(let id): NoteView(id: id, page: page).inCard()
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
        .frame(maxWidth: WritingLook.widest, alignment: .leading)
        .overlay(alignment: .leading) {
            stripe(id).color.frame(width: Look.stripe).accessibilityHidden(true)
        }
        .padding(.leading, spot.column)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(WritingLook.card)
        .overlay(alignment: .top) { if spot.hasTop { HairLine() } }
        .overlay(alignment: .bottom) { if spot.hasBottom { HairLine() } }
        // The purple line comes down from the lines above without a break. Side by side those can
        // be further to the right, so it goes along the top to get here.
        .overlay(alignment: .topLeading) {
            if case .finding = id {
                let end = spot.stripe ?? spot.column
                Look.agent.color
                    .frame(width: end + Look.stripe - spot.column, height: Look.stripe)
                    .offset(x: spot.column).accessibilityHidden(true)
            }
        }
    }

    private func stripe(_ id: WritingCardID?) -> TokenColour {
        switch id {
        case .note(let id): page.writing.isOpen(id) ? Look.accent : Look.needsYou
        case .privateNote(let id): page.notes.isOpen(id, in: .code) ? Look.accent : Look.controlEdge
        case .finding, .explain: Look.agent
        case .conversation: Look.faint
        case .refusal, nil: Look.controlEdge
        }
    }
}

extension View {
    func inCard() -> some View {
        padding(.leading, WritingLook.side).padding(.trailing, WritingLook.end)
            .padding(.top, 10).padding(.bottom, 11)
    }
}

// A card that's one line until you open it.
struct CardLine<What: View>: View {
    let open: () -> Void
    @ViewBuilder let what: What
    @State private var isPointedAt = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: 9) { what }
                .lineLimit(1)
                .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                .padding(.leading, WritingLook.side).padding(.trailing, WritingLook.end)
                .background(isPointedAt ? Look.hover.color : .clear)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isPointedAt = $0 }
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
    // A resolved one is one line until you open it.
    @State private var isOpen = false

    var body: some View {
        if let thread = page.writing.thread(id) {
            let talk = PRText.talk(thread)
            let folds = talk.isResolved && !page.writing.isAnswering(id)
            if folds, !isOpen {
                CardLine {
                    isOpen = true
                } what: {
                    line(talk)
                }
                .accessibilityLabel("Show resolved conversation")
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(talk.said) { said in
                        CommentView(
                            said: said, page: page,
                            isOutdated: talk.isOutdated && said.id == talk.said.first?.id)
                        if let comment = NodeID(said.id) {
                            SentCommentView(id: comment, page: page, section: .files)
                        }
                    }
                    if talk.isPart { SmallText("There\u{2019}s more on GitHub") }
                    HStack(alignment: .top, spacing: WritingLook.space) {
                        AnswerView(conversation: id, page: page, section: .files)
                        if folds {
                            Button("Fold") { isOpen = false }
                                .help("Hide resolved conversation")
                        }
                    }
                }
                .inCard()
            }
        }
    }

    @ViewBuilder private func line(_ talk: PRText.Talk) -> some View {
        Image(systemName: "checkmark").imageScale(.small).foregroundStyle(WritingLook.dim)
        if let first = talk.said.first {
            Text(first.author).font(WritingLook.text(.name, .semibold)).layoutPriority(1)
            Text(
                verbatim: first.text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            )
            .foregroundStyle(WritingLook.dim)
        }
        Spacer(minLength: 0)
        Text("Resolved").font(WritingLook.text(.second)).foregroundStyle(WritingLook.dim)
            .layoutPriority(1)
    }
}

// Who said it, when, and the words.
private struct CommentView: View {
    let said: PRText.Talk.Said
    let page: ReviewPage
    let isOutdated: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: WritingLook.space) {
                Text(said.author).font(WritingLook.text(.name, .semibold))
                Group {
                    Text(ShortTime.text(said.at, now: page.now, zone: page.zone))
                    if isOutdated { Text("Outdated") }
                }
                .font(WritingLook.text(.second)).foregroundStyle(WritingLook.dim)
            }
            .lineLimit(1)
            Prose(said.typed, hidesHints: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// Your reply to a conversation, and what else you can do about it.
struct AnswerView: View {
    let conversation: NodeID
    let page: ReviewPage
    let section: ReviewSection
    // At the foot of a card of its own, where Reply is as wide as the box it opens.
    var isFoot = false
    private var writing: ReviewWriting { page.writing }

    var body: some View {
        if let thread = writing.thread(conversation) {
            let reply = writing.reply(in: conversation)
            let isTicked = writing.isTicked(conversation)
            VStack(alignment: .leading, spacing: WritingLook.space) {
                if let reply {
                    DraftTextBody(
                        id: reply.id, text: reply.text, isFinished: reply.finished, page: page,
                        section: section, label: "Reply")
                    if writing.draft.lacksFix(reply) { SmallText(FixText.notIncluded) }
                }
                FixRow(item: conversation, page: page)
                HStack(spacing: WritingLook.padding) {
                    if reply == nil, thread.viewerCanReply {
                        if isFoot {
                            Button("Reply\u{2026}") { writing.reply(to: conversation) }
                                .buttonStyle(BoxButtonStyle())
                        } else {
                            Button("Reply") { writing.reply(to: conversation) }.help("Reply (R)")
                        }
                    }
                    if isFoot, writing.canResolve(conversation) || isTicked {
                        Button(isTicked ? "Keep open" : "Resolve") {
                            writing.resolve(conversation, !isTicked)
                        }
                        .disabled(writing.isLocked(conversation))
                        .help(
                            isTicked
                                ? "Leaves the conversation open"
                                : "Resolves the conversation when you submit")
                    } else if writing.canResolve(conversation) || isTicked {
                        Toggle(
                            "Resolve",
                            isOn: Binding(
                                get: { isTicked }, set: { writing.resolve(conversation, $0) })
                        )
                        .disabled(writing.isLocked(conversation))
                        .help("Resolves the conversation when you submit")
                    }
                    if thread.thread.isResolved, thread.viewerCanReopen {
                        Button("Reopen") {
                            writing.reopen(conversation, click: UserClick())
                        }
                        .disabled(!writing.canReopen)
                        .help(
                            page.links.reopen == nil
                                ? "Reopening is off in this version"
                                : "Reopens the conversation on GitHub now")
                    }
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
            configuration.label.foregroundStyle(Look.second.color)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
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
    // In Overview it says where it is, and takes you there.
    var isInOverview = false
    private var writing: ReviewWriting { page.writing }

    var body: some View {
        if let note = writing.note(id) {
            let place = note.anchor.place
            let isPlaced = writing.isPlaced(note)
            // It was a finding, and it still looks like one there, only quieter.
            let isFinding = isInOverview && note.finding != nil
            let view: (() -> Void)? =
                isInOverview && isPlaced && page.files.row(place.path) != nil
                ? { _ = page.showInCode(place, .note(id)) } : nil
            VStack(alignment: .leading, spacing: WritingLook.space) {
                if isFinding {
                    AgentBoxHead(
                        title: WritingText.place(place),
                        kind: note.finding.flatMap(page.findings.finding)?.finding.kind,
                        isQuiet: true
                    )
                    .help(place.path)
                } else if !isInOverview, writing.isOpen(id) {
                    HStack(spacing: WritingLook.space) {
                        Text("Comment").font(WritingLook.text(.name, .semibold))
                        Text(WritingText.place(place)).foregroundStyle(WritingLook.dim)
                            .truncationMode(.middle).help(place.path)
                    }
                    .lineLimit(1)
                } else if isInOverview || !isPlaced || place.startLine != nil || place.side == .left
                {
                    // With several lines nothing else says which.
                    HStack(spacing: WritingLook.space) {
                        Text(WritingText.place(place)).foregroundStyle(WritingLook.dim)
                            .help(place.path)
                        if let view { Button("View", action: view) }
                    }
                }
                VStack(alignment: .leading, spacing: WritingLook.space) {
                    if !isPlaced {
                        Text(
                            writing.hasMoved
                                ? "Outdated" : "Written on \(note.anchor.commit.short)")
                        Text(verbatim: note.anchor.text).font(WritingLook.code)
                            .foregroundStyle(WritingLook.dim).textSelection(.enabled)
                    }
                    if page.findings.isAgentsWords(note) {
                        SmallText(AgentReviewText.agentsWords)
                    }
                    DraftTextBody(
                        id: id, text: note.text, isFinished: note.finished, page: page,
                        section: isInOverview ? .overview : .files, label: "Comment",
                        suggests: place.side == .right, moves: !isPlaced && !isInOverview,
                        view: isFinding ? view : nil)
                }
                .padding(.leading, isFinding ? FindingLook.indent : 0)
            }
            .modifier(QuietBox(isOn: isFinding))
            .writingLook()
        }
    }
}

private struct QuietBox: ViewModifier {
    let isOn: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if isOn { content.agentBox(isQuiet: true) } else { content }
    }
}

// The words of a comment or a reply of yours: a box while you write, and otherwise the text with
// what you can do about it.
private struct DraftTextBody: View {
    let id: UUID
    let text: String
    let isFinished: Bool
    let page: ReviewPage
    // Where this one is. The other view has the same text and stays alive behind the one in front,
    // and there's only ever a box in that one.
    let section: ReviewSection
    let label: String
    var suggests = false
    var moves = false
    // To its lines, for one that has the button here.
    var view: (() -> Void)?
    private var writing: ReviewWriting { page.writing }

    var body: some View {
        VStack(alignment: .leading, spacing: WritingLook.space) {
            if writing.isOpen(id), page.section == section { box } else { words }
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
                .buttonStyle(WritingLook.mainButton)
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
            Button("Delete") { writing.delete(id) }
        }
        .padding(.top, 2)
        SmallText(WritingText.audience)
    }

    @ViewBuilder private var words: some View {
        HStack(spacing: 5) {
            Image(systemName: "pencil").fontWeight(.bold).accessibilityHidden(true)
            Text(isFinished ? "Draft \(label.lowercased())" : "Unfinished")
        }
        .font(WritingLook.text(.second)).foregroundStyle(WritingLook.dim)
        Prose(text)
        if writing.isLocked(id) {
            Text("Not fully sent").foregroundStyle(WritingLook.dim)
        } else {
            HStack(spacing: 7) {
                if let view { Button("View", action: view) }
                Button("Edit") { writing.edit(id) }
                if moves {
                    Button("Move to current line") { writing.moveHere(id) }
                        .disabled(!writing.canMoveHere)
                }
                Button("Delete") { writing.delete(id) }
            }
        }
    }
}

// MARK: - In Overview

// What your draft says about the whole pull request. It looks like a comment of yours, or like a
// finding you've added once there's one in it.
private struct DraftSummaryView: View {
    let page: ReviewPage

    var body: some View {
        let findings = page.findings
        let added = findings.inSummary
        let hasAgents = findings.hasAgentsSummary
        let isFinding = !added.isEmpty || hasAgents
        VStack(alignment: .leading, spacing: WritingLook.space) {
            if isFinding {
                AgentBoxHead(
                    title: AgentReviewText.isAboutAll,
                    // Of several there's no one answer.
                    kind: added.count == 1 && !hasAgents ? added[0].finding.kind : nil,
                    isQuiet: true)
            } else {
                Text(AgentReviewText.isAboutAll).foregroundStyle(WritingLook.dim)
            }
            VStack(alignment: .leading, spacing: WritingLook.space) {
                if findings.isSummaryAgentsWords { SmallText(AgentReviewText.agentsWords) }
                DraftTextBody(
                    id: ReviewWriting.summary, text: page.writing.draft.summary, isFinished: true,
                    page: page, section: .overview, label: "Comment")
            }
            .padding(.leading, isFinding ? FindingLook.indent : 0)
        }
        .modifier(QuietBox(isOn: isFinding))
    }
}

// Your comments, wherever they are, so none is out of reach when its file isn't in the list. The
// replies are with their conversations, apart from the ones whose conversation has gone.
struct DraftView: View {
    let page: ReviewPage

    var body: some View {
        let (notes, lost) = (page.writing.draft.comments, page.writing.lostReplies)
        let edits = page.sent.lost
        let hasSummary =
            !page.writing.draft.summary.trimmed().isEmpty
            || page.writing.isOpen(ReviewWriting.summary)
        if let trouble = page.writing.trouble { Text(trouble.message) }
        if hasSummary || !notes.isEmpty || !lost.isEmpty || !edits.isEmpty {
            VStack(alignment: .leading, spacing: FindingLook.gap) {
                PartTitle("Your draft")
                if hasSummary { DraftSummaryView(page: page) }
                ForEach(notes) { NoteView(id: $0.id, page: page, isInOverview: true) }
                ForEach(lost) { reply in
                    VStack(alignment: .leading, spacing: WritingLook.space) {
                        Text("The conversation this answers was deleted on GitHub.")
                        DraftTextBody(
                            id: reply.id, text: reply.text, isFinished: reply.finished, page: page,
                            section: .overview, label: "Reply")
                    }
                }
                ForEach(edits) { LostEditView(edit: $0, page: page) }
            }
            .writingLook()
        }
    }
}
