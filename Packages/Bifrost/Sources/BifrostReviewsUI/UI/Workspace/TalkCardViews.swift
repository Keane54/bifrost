// The conversations of Feedback (docs/behaviour/review-window.md, "Conversations"): each is a card,
// and so are the text of a review and a comment on the whole pull request.
import BifrostLook
import BifrostReviews
import SwiftUI

struct TalksView: View {
    let page: ReviewPage

    var body: some View {
        switch page.facts.talk {
        // Feedback has nothing until they're here.
        case nil: EmptyView()
        case .unread(let why):
            ReadProblem(page: page, text: "Couldn\u{2019}t load conversations", detail: why)
        case .whole(_, let at): Talks(at: at, isPart: false, agents: page.agentCards, page: page)
        case .part(_, let at): Talks(at: at, isPart: true, agents: page.agentCards, page: page)
        }
    }
}

// What the agent has comes from the file your draft is in, so it's read again with every letter you
// type. This one and the cards in it are only drawn again when something of it has changed, and
// they go by ReviewWriting.answers for your draft.
private struct Talks: View {
    let at: Date
    let isPart: Bool
    let agents: AgentCards
    let page: ReviewPage

    var body: some View {
        let cards = page.talkCards
        let all = page.talkItems(cards, agents)
        let talks = cards.flatMap(\.talks)
        if !all.isEmpty || !talks.isEmpty || isPart || page.facts.isTalkOld {
            // What the page goes to has to be there by then.
            let most = page.goal == nil ? page.talkFolds.drawn : .max
            let drawn = DrawnItems(all, most: most) { page.isFolded($0, agents) }
            // Not a lazy one, as that could take a box away with the keyboard in it.
            VStack(alignment: .leading, spacing: 10) {
                TalksHead(talks: talks, items: all, agents: agents, page: page)
                if page.facts.isTalkOld {
                    ReadProblem(page: page, text: "Couldn\u{2019}t refresh", from: at)
                }
                if isPart { Text("There are more on GitHub") }
                ForEach(drawn.items) { item in
                    switch item.what {
                    case .said(let card, let said):
                        SaidCard(item: item, card: card, said: said, agents: agents, page: page)
                    case .talk(let talk):
                        ConversationCard(item: item, talk: talk, agents: agents, page: page)
                    }
                }
            }
            // It starts again for each few. SwiftUI starts it in the middle of the drawing, and
            // the yield lets that end first, so what's there shows and a click gets its turn.
            .task(id: most) {
                await Task.yield()
                if !Task.isCancelled { page.talkFolds.drawMore(isAll: drawn.isAll) }
            }
            .task(id: page.talkFolds.opening) {
                await Task.yield()
                if !Task.isCancelled { page.talkFolds.openMore() }
            }
        }
    }
}

private struct TalksHead: View {
    let talks: [PRText.Talk]
    let items: [TalkItem]
    let agents: AgentCards
    let page: ReviewPage

    var body: some View {
        let hasResolved = talks.contains(where: \.isResolved)
        HStack(spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                PartTitle("Conversations")
                if !items.isEmpty || hasResolved {
                    Text("\(items.count { !$0.isResolved }) open")
                        .foregroundStyle(SoftLook.second.color)
                }
            }
            Spacer(minLength: 0)
            AddressButton(page: page)
            if hasResolved {
                HStack(spacing: 0) {
                    choice("Open", isAll: false)
                    Look.controlEdge.color.frame(width: 1)
                    choice("All", isAll: true)
                }
                .fixedSize()
                .border(Look.controlEdge.color)
            }
            let folds = items.filter { !page.staysOpen($0, agents) }
            if folds.count > 1 {
                let isAnyFolded = folds.contains { page.isFolded($0, agents) }
                Button(isAnyFolded ? "Unfold all" : "Fold all") {
                    page.talkFolds.foldAll(folds.map(\.fold), !isAnyFolded)
                }
                .buttonStyle(QuietLink())
            }
        }
        .lineLimit(1)
        .frame(minHeight: 24)
    }

    private func choice(_ title: String, isAll: Bool) -> some View {
        let isOn = page.talkFolds.showsAll == isAll
        return Button(title) { page.talkFolds.showsAll = isAll }
            .buttonStyle(WordButtonStyle(colour: isOn ? SoftLook.strong : SoftLook.second))
            .padding(.horizontal, 10).frame(height: 22)
            .background(isOn ? Look.selected.color : .clear)
            .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

// On your own pull request, while there's something the agent can take on.
private struct AddressButton: View {
    let page: ReviewPage

    var body: some View {
        if let work = page.agentWork, let action = action(work) {
            Button {
                page.run(action)
            } label: {
                HStack(spacing: AgentLook.gap) {
                    AgentIcon(icon: .agent, size: AgentLook.icon)
                    Text(AgentText.button(action, work.naming))
                }
            }
            .buttonStyle(AgentButtonStyle(isSmall: true))
        }
    }

    private func action(_ work: AgentWork) -> AgentAction? {
        if work.naming.hasComments, work.acts(.item(.handleNow)) { return .item(.handleNow) }
        return work.acts(.item(.handleCopilot)) ? .item(.handleCopilot) : nil
    }
}

@MainActor
private enum CardLook {
    static let head: CGFloat = 34
    static let side: CGFloat = 12
}

struct FoldArrow: View {
    let isFolded: Bool
    let what: String
    let fold: () -> Void

    var body: some View {
        Button(action: fold) {
            Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                .foregroundStyle(SoftLook.second.color)
                .rotationEffect(.degrees(isFolded ? 0 : 90))
                .frame(width: 12, height: 20)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(what)
        .accessibilityValue(isFolded ? "Collapsed" : "Expanded")
    }
}

// A card with its first line, which folds it, and what's in it once it's open.
private struct TalkBox<State: View, Content: View>: View {
    let place: String
    var path = ""
    var isOutdated = false
    let last: PRText.Talk.Said?
    let count: String
    let isNew: Bool
    let isFolded: Bool
    // What waits for you, or what you're answering, stays open.
    let canFold: Bool
    let fold: () -> Void
    @ViewBuilder let state: State
    @ViewBuilder let content: Content
    @SwiftUI.State private var isPointedAt = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            head
            if !isFolded {
                HairLine()
                content
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SoftLook.sideBar.color)
        .overlay {
            Rectangle().strokeBorder(Look.hairline.color).allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private var head: some View {
        HStack(spacing: 10) {
            if canFold { FoldArrow(isFolded: isFolded, what: name, fold: fold) }
            Text(verbatim: place).font(OverviewLook.font(.name, .semibold))
                .foregroundStyle(SoftLook.strong.color)
                .truncationMode(.middle).layoutPriority(1).help(path)
            if isOutdated {
                Text("Outdated").font(OverviewLook.font(.second))
                    .foregroundStyle(SoftLook.second.color).fixedSize()
            }
            if isFolded, let last {
                Text(verbatim: PRText.line(last.text))
                    .foregroundStyle(SoftLook.second.color)
            }
            Spacer(minLength: 0)
            Group {
                state
                if isFolded, isNew { NewMark() }
                Text(count).foregroundStyle(SoftLook.second.color)
                    .accessibilityLabel(count == "1" ? "1 comment" : "\(count) comments")
            }
            .font(OverviewLook.font(.second, .semibold))
            .fixedSize()
        }
        .lineLimit(1)
        .padding(.horizontal, CardLook.side)
        .frame(maxWidth: .infinity, minHeight: CardLook.head, alignment: .leading)
        .background((canFold && isPointedAt ? SoftLook.raised : SoftLook.band).color)
        .contentShape(.rect)
        .onHover { isPointedAt = $0 }
        .onTapGesture { if canFold { fold() } }
    }

    private var name: String {
        let words: [String?] = [place, isOutdated ? "outdated" : nil, isNew ? "new" : nil]
        return words.compactMap(\.self).joined(separator: ", ")
    }
}

private struct NewMark: View {
    var body: some View {
        Text("New").font(OverviewLook.font(.second, .semibold)).foregroundStyle(Look.accent.color)
    }
}

// Two letters in a square. It tells you, a bot and everybody else apart.
private struct Initials: View {
    let said: PRText.Talk.Said
    let isYou: Bool
    var size: CGFloat = 18

    var body: some View {
        let colour = isYou ? Look.needsYou : said.isBot ? Look.agent : Look.accent
        Text(verbatim: isYou ? "ME" : PRText.initials(said.author))
            .font(.system(size: 9, weight: .semibold, design: .monospaced))
            .foregroundStyle(colour.color)
            .frame(width: size, height: size)
            .background(colour.opacity(0.2).color)
            .accessibilityHidden(true)
    }
}

struct Who: View {
    let said: PRText.Talk.Said
    let page: ReviewPage

    var body: some View {
        let isYou = page.isYou(said.author)
        Initials(said: said, isYou: isYou)
        Text(isYou ? "You" : said.author).font(OverviewLook.font(.name, .semibold))
            .foregroundStyle(SoftLook.strong.color)
            .truncationMode(.middle)
    }
}

struct Age: View {
    let at: Date
    let page: ReviewPage

    var body: some View {
        Text(ShortTime.age(at, now: page.now, zone: page.zone))
            .foregroundStyle(SoftLook.second.color).monospacedDigit().fixedSize()
            .help(ShortTime.text(at, now: page.now, zone: page.zone))
    }
}

// One comment, with what you can change about your own.
private struct SaidInCard: View {
    let said: PRText.Talk.Said
    var isNew = false
    let page: ReviewPage
    // Only one in a conversation can be changed from here.
    var isInTalk = true

    var body: some View {
        let isYou = page.isYou(said.author)
        HStack(alignment: .top, spacing: 10) {
            Initials(said: said, isYou: isYou, size: 20)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(isYou ? "You" : said.author).font(OverviewLook.font(.name, .semibold))
                        .foregroundStyle(SoftLook.strong.color)
                        .truncationMode(.middle)
                    Age(at: said.at, page: page)
                    if isNew { NewMark() }
                }
                .lineLimit(1)
                if !said.text.isEmpty { Prose(said.typed, hidesHints: true) }
                if isInTalk, let comment = NodeID(said.id) {
                    SentCommentView(id: comment, page: page, section: .feedback)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - A review, or a comment on the whole

private struct SaidCard: View {
    let item: TalkItem
    let card: TalkCard
    let said: PRText.Talk.Said
    let agents: AgentCards
    let page: ReviewPage

    var body: some View {
        let isFolded = page.isFolded(item, agents)
        let id = NodeID(card.id)
        TalkBox(
            place: AgentReviewText.isAboutAll, last: said, count: "1", isNew: item.isNew,
            isFolded: isFolded, canFold: !page.staysOpen(item, agents)
        ) {
            page.talkFolds.fold(item.fold, !isFolded)
        } state: {
            verdict
        } content: {
            SaidInCard(said: said, isNew: item.isNew, page: page, isInTalk: false)
                .padding(EdgeInsets(top: 10, leading: 14, bottom: 12, trailing: CardLook.side))
            if let about = id.flatMap({ agents.about[$0] }) {
                HairLine()
                AgentPart(card: about, page: page)
            }
            if let fix = id.flatMap({ agents.fixes[$0] }) {
                HairLine()
                FixLine(fix: fix, page: page).padding(.horizontal, CardLook.side)
                    .padding(.vertical, 10)
            }
        }
        .id(card.id)
    }

    @ViewBuilder private var verdict: some View {
        switch card.kind {
        case .review(.changesRequested):
            Text("Requested changes").foregroundStyle(Look.failed.color)
        case .review(.approved): Text("Approved").foregroundStyle(Look.passed.color)
        case .review(.dismissed): Text("Dismissed").foregroundStyle(SoftLook.second.color)
        case .review, .comment, .conversation: EmptyView()
        }
    }
}

// MARK: - A conversation

private struct ConversationCard: View {
    let item: TalkItem
    let talk: PRText.Talk
    let agents: AgentCards
    let page: ReviewPage

    var body: some View {
        if let id = talk.conversation, let full = page.writing.thread(id) {
            let isFolded = page.isFolded(item, agents)
            TalkBox(
                place: place(full), path: talk.path ?? "", isOutdated: talk.isOutdated,
                last: talk.said.last, count: "\(talk.said.count)\(talk.isPart ? "+" : "")",
                isNew: item.isNew, isFolded: isFolded, canFold: !page.staysOpen(item, agents)
            ) {
                page.talkFolds.fold(item.fold, !isFolded)
            } state: {
                state(id)
            } content: {
                let code = HunkLine.of(full)
                if !code.isEmpty {
                    let marked = HunkLine.marked(by: full, in: code)
                    HunkView(lines: code, marks: .comment(lines: marked))
                        .background(SoftLook.field.color)
                    HairLine()
                }
                said
                foot(id, full)
            }
            .overlay {
                if page.talkFolds.current == id {
                    Rectangle().strokeBorder(Look.accent.color).allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .id(talk.id)
        }
    }

    // "Outdated" stands beside it.
    private func place(_ full: FullThread) -> String {
        guard talk.isOutdated else { return talk.place ?? "" }
        return full.thread.path.split(separator: "/").last.map(String.init) ?? full.thread.path
    }

    @ViewBuilder private func state(_ id: NodeID) -> some View {
        if page.writing.answers.ticked.contains(id) {
            Text("Resolves when you submit").foregroundStyle(Look.passed.color)
        } else if talk.isResolved {
            Text("Resolved").foregroundStyle(Look.passed.color)
        }
    }

    // The ones after yours are what you haven't answered.
    private var said: some View {
        let yours = talk.said.lastIndex { page.isYou($0.author) } ?? -1
        return VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(talk.said.enumerated()), id: \.element.id) { at, said in
                SaidInCard(said: said, isNew: item.isNew && at > yours, page: page)
            }
            if talk.isPart {
                Text("There\u{2019}s more on GitHub").foregroundStyle(SoftLook.second.color)
                    .padding(.leading, 30)
            }
        }
        .padding(EdgeInsets(top: 10, leading: 14, bottom: 12, trailing: CardLook.side))
    }

    @ViewBuilder private func foot(_ id: NodeID, _ full: FullThread) -> some View {
        if let about = agents.about[id] {
            HairLine()
            AgentPart(card: about, page: page)
        }
        let isInCode = ReviewPage.place(full).map(page.isInCode) == true
        if page.writing.hasAnswer(id) || agents.fixes[id] != nil || isInCode {
            HairLine()
            AnswerView(
                conversation: id, fix: agents.fixes[id], page: page, section: .feedback,
                openFile: isInCode ? { _ = page.showInCode(id) } : nil
            )
            .padding(.horizontal, CardLook.side).padding(.vertical, 10)
        }
    }
}

// A few lines of code: the last ones a conversation is about, as GitHub gave them with it, or the
// ones of a finding or a fix.
struct HunkView: View {
    // Beside the ones it's about: all of a finding's, and the last of a conversation's.
    enum Marks: Equatable {
        case agent, comment(lines: Int)
    }

    let lines: [HunkLine]
    var marks: Marks?

    var body: some View {
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(lines.indices, id: \.self) { at in
                    line(lines[at]).overlay(alignment: .leading) {
                        if case .comment(let count) = marks, at >= lines.count - count {
                            Look.accent.color.frame(width: 2).accessibilityHidden(true)
                        }
                    }
                }
            }
            .font(WritingLook.code)
            .padding(.vertical, 3)
            .textSelection(.enabled)
        }
    }

    private func line(_ line: HunkLine) -> some View {
        HStack(spacing: marks == .agent ? 6 : 12) {
            Text(verbatim: "\(line.number)").monospacedDigit()
                .foregroundStyle((marks == .agent ? SoftLook.agentText : SoftLook.faint).color)
                .frame(width: 32, alignment: .trailing)
                .padding(.trailing, marks == .agent ? 12 : 0)
                .frame(minHeight: 20)
                .background(marks == .agent ? Look.agent.opacity(0.25).color : .clear)
                .overlay(alignment: .trailing) {
                    if marks == .agent { Look.agent.color.frame(width: 2) }
                }
            Text(verbatim: CodeText.visible("\(sign(line.kind)) \(line.text)"))
                .foregroundStyle(SoftLook.text.color)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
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
