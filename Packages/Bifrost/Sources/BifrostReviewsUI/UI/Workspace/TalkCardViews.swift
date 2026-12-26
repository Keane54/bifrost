// The conversations of Overview (docs/behaviour/review-window.md, "Conversations"): each review is
// a card, and what it started hangs from it.
import BifrostLook
import BifrostReviews
import SwiftUI

struct TalksView: View {
    let page: ReviewPage

    var body: some View {
        switch page.facts.talk {
        case nil: Text("Loading conversations\u{2026}").foregroundStyle(Look.second.color)
        case .unread(let why):
            ReadProblem(page: page, text: "Couldn\u{2019}t load conversations", detail: why)
        case .whole(_, let at): talks(at, isPart: false)
        case .part(_, let at): talks(at, isPart: true)
        }
    }

    @ViewBuilder
    private func talks(_ at: Date, isPart: Bool) -> some View {
        let (cards, agents) = (page.talkCards, page.agentCards)
        // The resolved ones that hang from nothing.
        let hidden = cards.count {
            $0.kind == .conversation && !$0.talks.contains { page.shows($0, agents) }
        }
        // What the page goes to has to be there by then.
        let most = page.goal == nil ? page.talkFolds.drawn : .max
        let drawn = DrawnCards(cards, most: most) { page.shows($0, agents) }
        // Not a lazy one, as that could take a box away with the keyboard in it.
        VStack(alignment: .leading, spacing: 12) {
            TalksHead(talks: cards.flatMap(\.talks), page: page)
            if page.facts.isTalkOld {
                ReadProblem(page: page, text: "Couldn\u{2019}t refresh", from: at)
            }
            if isPart {
                Text("There are more on GitHub")
            } else if cards.isEmpty {
                Text("No conversations yet").foregroundStyle(Look.second.color)
            }
            ForEach(drawn.cards) { one in
                if one.card.kind == .conversation {
                    ForEach(one.card.talks.filter { page.shows($0, agents) }) {
                        ConversationCard(talk: $0, agents: agents, page: page)
                    }
                } else {
                    ReviewCard(card: one.card, most: one.talks, agents: agents, page: page)
                }
            }
            if hidden > 0, drawn.isAll { ShowResolved(count: hidden, page: page) }
        }
        // It starts again for each few. SwiftUI starts it in the middle of the drawing, and the
        // yield lets that end first, so what's there shows and a click gets its turn.
        .task(id: most) {
            await Task.yield()
            if !Task.isCancelled { page.talkFolds.drawMore(isAll: drawn.isAll) }
        }
    }
}

private struct TalksHead: View {
    let talks: [PRText.Talk]
    let page: ReviewPage

    var body: some View {
        let resolved = talks.count(where: \.isResolved)
        HStack(spacing: 10) {
            PartTitle("Conversations")
            if !talks.isEmpty {
                Text(
                    "\(talks.count - resolved) open" + (resolved > 0 ? ", \(resolved) done" : "")
                )
                .foregroundStyle(Look.second.color)
            }
            Spacer(minLength: 0)
            if resolved > 0 {
                HStack(spacing: 0) {
                    choice("Open", isAll: false)
                    Look.controlEdge.color.frame(width: 1)
                    choice("All", isAll: true)
                }
                .fixedSize()
                .border(Look.controlEdge.color)
            }
            if talks.count > 1 {
                HStack(spacing: 4) {
                    KeyCap("J")
                    KeyCap("K")
                }
                .help("Next and previous conversation")
            }
        }
        .lineLimit(1)
        .padding(.bottom, 2)
    }

    private func choice(_ title: String, isAll: Bool) -> some View {
        let isOn = page.talkFolds.showsAll == isAll
        return Button(title) { page.talkFolds.showsAll = isAll }
            .buttonStyle(WordButtonStyle(colour: isOn ? Look.strong : Look.second))
            .padding(.horizontal, 10).frame(height: 22)
            .background(isOn ? Look.selected.color : .clear)
            .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct KeyCap: View {
    let key: String

    init(_ key: String) { self.key = key }

    var body: some View {
        Text(key).font(OverviewLook.font(.second)).foregroundStyle(Look.second.color)
            .frame(width: 18, height: 16)
            .border(Look.controlEdge.color)
    }
}

private struct ShowResolved: View {
    let count: Int
    let page: ReviewPage

    var body: some View {
        Button("\(count) done") { page.talkFolds.showsAll = true }
            .buttonStyle(QuietLink())
            .frame(height: CardLook.head)
            .help("Show the resolved conversations")
    }
}

@MainActor
private enum CardLook {
    static let head: CGFloat = 34
    static let side: CGFloat = 13
    // From the line to what hangs from it.
    static let branch: CGFloat = 21
    static let line = Look.controlEdge.color
}

extension View {
    fileprivate func cardEdge() -> some View {
        frame(maxWidth: .infinity, alignment: .leading).border(Look.hairline.color)
    }

    // The head of a card. A click on it folds the card, when it can.
    fileprivate func cardHead(_ fold: (() -> Void)? = nil) -> some View {
        lineLimit(1)
            .padding(.horizontal, CardLook.side)
            .frame(maxWidth: .infinity, minHeight: CardLook.head, alignment: .leading)
            .background(Look.band.color)
            .contentShape(.rect)
            .onTapGesture { fold?() }
    }

    // The piece of line that goes from the one at the left to this.
    fileprivate func onBranch(at y: CGFloat = CardLook.head / 2) -> some View {
        overlay(alignment: .topLeading) {
            CardLook.line.frame(width: CardLook.branch, height: 1)
                .offset(x: -CardLook.branch, y: y)
                .accessibilityHidden(true)
        }
    }
}

struct FoldArrow: View {
    let isFolded: Bool
    let what: String
    let fold: () -> Void

    var body: some View {
        Button(action: fold) {
            Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                .foregroundStyle(Look.second.color)
                .rotationEffect(.degrees(isFolded ? 0 : 90))
                .frame(width: 12, height: 20)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(what)
        .accessibilityValue(isFolded ? "Collapsed" : "Expanded")
    }
}

// What hangs from a card or a comment, with the line at the left. A click on the line folds it.
private struct Branches<Content: View>: View {
    let what: String
    var inset: CGFloat = 10
    let fold: () -> Void
    @ViewBuilder let content: Content
    @State private var isPointedAt = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .padding(.leading, inset + CardLook.branch)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .leading) {
                Button(action: fold) {
                    (isPointedAt ? Look.accent.color : CardLook.line)
                        .frame(width: isPointedAt ? 2 : 1)
                        .frame(width: 17)
                        .frame(maxHeight: .infinity)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .onHover { isPointedAt = $0 }
                .offset(x: inset - 8)
                .help(what)
                .accessibilityLabel(what)
            }
    }
}

// The same once it's folded.
private struct Folded: View {
    let title: String
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 7) {
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                Text(title)
            }
            .frame(height: 24)
            .contentShape(.rect)
        }
        .buttonStyle(QuietLink())
    }
}

// Two letters in a square. It tells you, a bot and everybody else apart.
private struct Initials: View {
    let said: PRText.Talk.Said
    let isYou: Bool

    var body: some View {
        let colour = isYou ? Look.needsYou : said.isBot ? Look.agent : Look.accent
        Text(verbatim: isYou ? "ME" : PRText.initials(said.author))
            .font(.system(size: 9, weight: .semibold, design: .monospaced))
            .foregroundStyle(colour.color)
            .frame(width: 18, height: 18)
            .background(colour.opacity(0.2).color)
            .accessibilityHidden(true)
    }
}

struct Who: View {
    let said: PRText.Talk.Said
    let page: ReviewPage

    var body: some View {
        let isYou = said.author.lowercased() == page.viewer.lowercased()
        Initials(said: said, isYou: isYou)
        Text(isYou ? "You" : said.author).font(OverviewLook.font(.name, .semibold))
            .foregroundStyle(Look.strong.color)
            .truncationMode(.middle)
    }
}

struct Age: View {
    let at: Date
    let page: ReviewPage

    var body: some View {
        Text(ShortTime.age(at, now: page.now, zone: page.zone))
            .foregroundStyle(Look.second.color).monospacedDigit().fixedSize()
            .help(ShortTime.text(at, now: page.now, zone: page.zone))
    }
}

// MARK: - A review, or a comment on the whole

private struct ReviewCard: View {
    let card: TalkCard
    // How many of its conversations are drawn by now.
    let most: Int
    let agents: AgentCards
    let page: ReviewPage

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let said = card.said { words(said).id(card.id) }
            if !card.talks.isEmpty { talks.padding(.top, 12) }
        }
    }

    private var folds: TalkFolds { page.talkFolds }

    @ViewBuilder private func words(_ said: PRText.Talk.Said) -> some View {
        // A bot can go on for pages, and what it found is in its conversations.
        let item = NodeID(card.id)
        let about = item.flatMap { agents.about[$0] }
        let canFold =
            about == nil && said.isBot && Prose.isLong(said.typed, lines: 4, hidesHints: true)
        let isFolded = canFold && folds.isFolded(.words(card.id), usually: true)
        let fold = { folds.fold(.words(card.id), !isFolded) }
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                if canFold { FoldArrow(isFolded: isFolded, what: "Comment", fold: fold) }
                Who(said: said, page: page)
                verdict.layoutPriority(1)
                if isFolded {
                    Text(verbatim: OverviewPoints.line(said.text))
                        .foregroundStyle(Look.second.color)
                }
                Spacer(minLength: 0)
                Age(at: said.at, page: page)
            }
            .cardHead(canFold ? fold : nil)
            if !isFolded, !said.text.isEmpty {
                HairLine()
                Prose(said.typed, hidesHints: true)
                    .padding(.horizontal, CardLook.side).padding(.vertical, 11)
            }
            if let about {
                HairLine()
                AgentPart(card: about, page: page)
            }
            if let fix = item.flatMap({ agents.fixes[$0] }) {
                HairLine()
                FixLine(fix: fix, page: page)
                    .padding(.horizontal, CardLook.side).padding(.vertical, 8)
            }
        }
        .cardEdge()
    }

    @ViewBuilder private var verdict: some View {
        switch card.kind {
        case .review(.changesRequested):
            StateIcon(state: .failed)
            Text("requested changes").foregroundStyle(Look.failed.color)
        case .review(.approved):
            StateIcon(state: .passed)
            Text("approved").foregroundStyle(Look.passed.color)
        case .review(let state):
            PointIcon(icon: .talk, size: 14)
            Text(state == .dismissed ? "reviewed, dismissed since" : "commented")
                .foregroundStyle(Look.second.color)
        case .comment: Text("on the whole").foregroundStyle(Look.second.color)
        case .conversation: EmptyView()
        }
    }

    @ViewBuilder private var talks: some View {
        let shown = card.talks.filter { page.shows($0, agents) }
        let hidden = card.talks.count - shown.count
        if page.isFolded(card, agents) {
            Folded(
                title: card.talks.count == 1
                    ? "1 conversation" : "\(card.talks.count) conversations"
            ) {
                folds.fold(.talks(card.id), false)
            }
            .padding(.leading, 6)
        } else {
            Branches(what: "Fold these conversations") {
                folds.fold(.talks(card.id), true)
            } content: {
                ForEach(shown.prefix(most)) {
                    ConversationCard(talk: $0, agents: agents, page: page).onBranch()
                }
                if hidden > 0, shown.count <= most {
                    // In line with what's in the cards, clear of the line that leads to it.
                    ShowResolved(count: hidden, page: page)
                        .padding(.leading, CardLook.side)
                        .onBranch()
                }
            }
        }
    }
}

// MARK: - A conversation

private struct ConversationCard: View {
    let talk: PRText.Talk
    let agents: AgentCards
    let page: ReviewPage

    var body: some View {
        if let id = talk.conversation, let full = page.writing.thread(id) {
            let isFolded = page.isFolded(talk, agents)
            VStack(alignment: .leading, spacing: 0) {
                head(id, full, isFolded: isFolded)
                if !isFolded {
                    HairLine()
                    HunkView(lines: HunkLine.of(full))
                    said(id).padding(.horizontal, CardLook.side).padding(.vertical, 12)
                    if let about = agents.about[id] {
                        HairLine()
                        AgentPart(card: about, page: page)
                    }
                    if page.writing.hasAnswer(id) || agents.fixes[id] != nil {
                        HairLine()
                        AnswerView(
                            conversation: id, fix: agents.fixes[id], page: page,
                            section: .overview, isFoot: true
                        )
                        .padding(.horizontal, 12).padding(.vertical, 9)
                    }
                }
            }
            .cardEdge()
            .overlay {
                if page.talkFolds.current == id {
                    Rectangle().strokeBorder(Look.accent.color).allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .id(talk.id)
        }
    }

    private func head(_ id: NodeID, _ full: FullThread, isFolded: Bool) -> some View {
        let canFold = !page.staysOpen(id, agents)
        let fold = { page.talkFolds.fold(.talk(id), !isFolded) }
        return HStack(spacing: 8) {
            if canFold { FoldArrow(isFolded: isFolded, what: "Conversation", fold: fold) }
            if talk.isResolved {
                StateIcon(state: .passed)
            } else {
                PointIcon(icon: .talk, size: 14)
            }
            place(id, full).layoutPriority(isFolded ? 1 : 0)
            if isFolded, let first = talk.said.first {
                Text(verbatim: "\(first.author): \(OverviewPoints.line(first.text))")
                    .foregroundStyle(Look.second.color)
            }
            Spacer(minLength: 0)
            state(id).fixedSize()
            if talk.said.count > 1 {
                Text(replies).foregroundStyle(Look.second.color).fixedSize()
            }
        }
        .cardHead(canFold ? fold : nil)
    }

    @ViewBuilder private func place(_ id: NodeID, _ full: FullThread) -> some View {
        let text = Text(verbatim: talk.place ?? "").foregroundStyle(Look.strong.color)
            .truncationMode(.middle)
        if let place = ReviewPage.place(full), page.isInCode(place) {
            Button {
                _ = page.showInCode(id)
            } label: {
                text
            }
            .buttonStyle(QuietLink()).help("Show \(talk.path ?? "") in Files")
        } else {
            text.help(talk.path ?? "")
        }
    }

    @ViewBuilder private func state(_ id: NodeID) -> some View {
        if page.writing.isTicked(id) {
            Text("Resolves when you submit").foregroundStyle(Look.passed.color)
        } else if talk.isResolved {
            Text("Resolved").foregroundStyle(Look.second.color)
        } else {
            Text("Open").foregroundStyle(Look.needsYou.color)
        }
    }

    private var replies: String {
        let count = talk.said.count - 1
        return talk.isPart ? "\(count)+ replies" : count == 1 ? "1 reply" : "\(count) replies"
    }

    @ViewBuilder private func said(_ id: NodeID) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let first = talk.said.first { SaidInCard(said: first, page: page) }
            if talk.said.count > 1 {
                let part = TalkFold.replies(id)
                // Something you're writing in there stays on the screen.
                if page.talkFolds.isFolded(part), !page.writing.isAnswering(id) {
                    Folded(title: replies) { page.talkFolds.fold(part, false) }.padding(.top, 8)
                } else {
                    Branches(what: "Fold the replies") {
                        page.talkFolds.fold(part, true)
                    } content: {
                        ForEach(talk.said.dropFirst()) {
                            SaidInCard(said: $0, page: page).onBranch(at: 9)
                        }
                    }
                    .padding(.top, 12)
                }
            }
            if talk.isPart {
                Text("There\u{2019}s more on GitHub").foregroundStyle(Look.second.color)
                    .padding(.top, 10)
            }
        }
    }
}

private struct SaidInCard: View {
    let said: PRText.Talk.Said
    let page: ReviewPage

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Who(said: said, page: page)
                Age(at: said.at, page: page)
            }
            .lineLimit(1)
            Prose(said.typed, hidesHints: true)
            if let comment = NodeID(said.id) {
                SentCommentView(id: comment, page: page, section: .overview)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// The last lines of the code it's about, as GitHub gave them with the conversation.
struct HunkView: View {
    let lines: [HunkLine]

    var body: some View {
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(lines.indices, id: \.self) { line(lines[$0]) }
            }
            .font(WritingLook.code)
            .padding(.vertical, 3)
            .textSelection(.enabled)
            HairLine()
        }
    }

    private func line(_ line: HunkLine) -> some View {
        HStack(spacing: 12) {
            Text(verbatim: "\(line.number)").monospacedDigit()
                .foregroundStyle(Look.faint.color)
                .frame(width: 40, alignment: .trailing)
            Text(verbatim: CodeText.visible("\(sign(line.kind)) \(line.text)"))
                .foregroundStyle(Look.text.color)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, minHeight: 19, alignment: .leading)
        .background(background(line.kind))
    }

    private func sign(_ kind: HunkLine.Kind) -> String {
        switch kind {
        case .added: "+"
        case .removed: "\u{2212}"
        case .both: " "
        }
    }

    private func background(_ kind: HunkLine.Kind) -> Color {
        switch kind {
        case .added: Look.addedLine.color
        case .removed: Look.removedLine.color
        case .both: .clear
        }
    }
}
