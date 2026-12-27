// Overview of the review window: what the pull request is about, what the agent needs from you, a
// few rows that say how it stands, and who has reviewed it (docs/behaviour/review-window.md,
// "Overview" and "The rows").
import AppKit
import BifrostFoundation
import BifrostLook
import BifrostReviews
import SwiftUI

// The measurements of Overview and Checks, in points.
@MainActor
enum OverviewLook {
    static let top: CGFloat = 20
    // The widest that Overview, Feedback and Checks get.
    static let column: CGFloat = 840
    static let icon: CGFloat = 16

    static func font(_ role: Look.Role, _ weight: NSFont.Weight? = nil) -> Font {
        QueueLook.font(role, weight)
    }
}

struct OverviewView: View {
    let page: ReviewPage

    var body: some View {
        if let row = page.row, case .unread(let why)? = page.facts.head,
            case .unread? = page.facts.talk
        {
            NotLoaded(page: page, pr: row.id, why: why)
        } else if let row = page.row {
            ScrollView {
                OverviewContent(row: row, page: page).frame(maxWidth: .infinity)
            }
            .contentMargins(.top, OverviewLook.top, for: .scrollContent)
            // Another pull request starts at the top.
            .id(row.id)
            // The new commits need the comparison.
            .task(id: row.id) { page.files.loadOnce() }
        } else if let pr = page.pr, page.list.phase == .on {
            KeptTextView(page: page, pr: pr).id(pr)
        } else {
            EmptyPage()
        }
    }
}

// Everything in the column. A test looks at it without the scrolling, as SwiftUI doesn't give it
// what's in there.
struct OverviewContent: View {
    let row: PRQueueRow
    let page: ReviewPage

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            OverviewHead(row: row, page: page)
            // How high each part gets depends on what's in it, so it all comes in one go.
            if page.facts.isRead {
                parts
            } else {
                LoadingText().padding(.top, 16)
            }
        }
        .font(OverviewLook.font(.name))
        .foregroundStyle(SoftLook.text.color)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(EdgeInsets(top: 28 - OverviewLook.top, leading: 24, bottom: 60, trailing: 24))
        .frame(maxWidth: OverviewLook.column + 48)
    }

    @ViewBuilder private var parts: some View {
        let work = page.agentWork
        DescriptionView(page: page).padding(.top, 16)
        // It's there exactly when its row isn't.
        if work?.needsYou != nil {
            HuginnCard(page: page).padding(.top, 24)
        }
        VStack(spacing: 0) {
            HairLine()
            ForEach(page.overviewRows(work)) { row in
                OverviewRowView(row: row, work: work, page: page)
            }
        }
        .padding(.top, 22)
        ReviewersView(page: page)
    }
}

// "Loading…", once it takes long enough to wonder. Before that it would only flash.
struct LoadingText: View {
    static let delay = Duration.milliseconds(300)
    @State private var isShown = false

    var body: some View {
        Text("Loading\u{2026}").foregroundStyle(SoftLook.second.color)
            .keepsPlace(isShown: isShown)
            .task {
                try? await Task.sleep(for: Self.delay)
                isShown = !Task.isCancelled
            }
    }
}

// Nothing of it could be read.
private struct NotLoaded: View {
    let page: ReviewPage
    let pr: PRKey
    let why: String?

    var body: some View {
        VStack(spacing: 10) {
            Text(verbatim: "Couldn\u{2019}t load \(pr.repo.name) #\(pr.number)")
                .font(OverviewLook.font(.heading))
            if let why { Text(why).font(OverviewLook.font(.note)) }
            Button("Try again") { page.facts.read() }
                .buttonStyle(LookButtonStyle(style: QueueLook.style, small: true))
                .disabled(page.facts.isReading)
        }
        .foregroundStyle(SoftLook.second.color)
        .multilineTextAlignment(.center)
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - The top

struct OverviewHead: View {
    let row: PRQueueRow
    let page: ReviewPage

    var body: some View {
        let head = page.facts.head?.value?.read
        VStack(alignment: .leading, spacing: 6) {
            Text(row.title).font(OverviewLook.font(.title)).tracking(Look.Role.title.tracking)
                .lineHeight(.exact(points: Look.Role.title.line))
                .foregroundStyle(SoftLook.strong.color)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 16) {
                badge(head)
                Text(row.isYours ? "You" : row.author).truncationMode(.middle)
                SizeText(size: row.size).fixedSize()
                // The list doesn't have it of one you've only reviewed. It's the last of the line,
                // so nothing that's there already moves when it comes.
                if let files = row.size?.files ?? page.facts.head?.value?.files, files > 0 {
                    Text(files == 1 ? "1 file" : "\(files) files").fixedSize()
                }
            }
            .font(OverviewLook.font(.name))
            .tracking(Look.Role.name.tracking)
            .foregroundStyle(SoftLook.second.color)
            .lineLimit(1)
            .frame(minHeight: 20)
            .contentShape(.rect)
            .help(head.map(tip) ?? "")
        }
    }

    // Only when it isn't simply open. The list knows it too, so it's there from the start.
    @ViewBuilder private func badge(_ head: HeadRead?) -> some View {
        let state = page.mergedInto == nil ? head?.state ?? row.state : .merged
        let badge = PRBadge(state, isDraft: page.ready.isDraft)
        if badge != .open { PRBadgeView(badge: badge) }
    }

    private func tip(_ head: HeadRead) -> String {
        "\(head.headRef) into \(head.baseRef)\nLatest commit \(head.head.short)"
    }
}

// MARK: - What it's about

struct DescriptionView: View {
    let page: ReviewPage
    @State private var isOpen = false

    private static let shortLines = 3
    private static let space = 6.0

    var body: some View {
        if case .unread(let why)? = page.facts.talk {
            // The replies and the reviewers come with it, so this is said for those too.
            ReadProblem(page: page, text: "Couldn\u{2019}t load description", detail: why)
        } else {
            description
        }
    }

    private func more(_ title: String, _ run: @escaping () -> Void) -> some View {
        Button(title, action: run).buttonStyle(QuietLink(isUnderlined: true))
            .font(OverviewLook.font(.prose))
    }

    @ViewBuilder private var description: some View {
        let all = (page.facts.talk?.value?.body ?? "").replacing("\r\n", with: "\n")
        let own = PRText.body(all)
        // What it's for is in the first paragraph, and the lists and tables can wait.
        // One that lost some of its code isn't in the text any more.
        let lead = isOpen ? nil : PRText.lead(own).flatMap { all.contains($0) ? $0 : nil }
        let text = lead ?? all
        if !own.isEmpty {
            VStack(alignment: .leading, spacing: Self.space) {
                Prose(text, lines: isOpen ? nil : Self.shortLines, hidesHints: true)
                if isOpen || isMore(than: text, of: own) {
                    more(isOpen ? "Show less" : "Show more") { isOpen.toggle() }
                }
            }
        }
    }

    private func isMore(than text: String, of own: String) -> Bool {
        PRText.body(text) != own
            || Prose.isLong(text, lines: Self.shortLines, hidesHints: true)
    }
}

// MARK: - The rows

// One row, and what's in it once it's open.
struct OverviewRowView: View {
    let row: OverviewRow
    let work: AgentWork?
    let page: ReviewPage

    private var fold: TalkFold? {
        guard row.opens else { return nil }
        return switch row.kind {
        case .merge: .merge
        case .commits: .commits
        case .replies: .said
        case .huginn: nil
        }
    }

    var body: some View {
        let isOpen = fold.map { !page.talkFolds.isFolded($0, usually: true) }
        PageRow(
            // Its lines say all of that.
            name: row.name, summary: isOpen == true && row.kind == .merge ? "" : row.summary,
            isOpen: isOpen, press: press
        ) {
            OverviewIconView(icon: row.icon, size: OverviewLook.icon)
        } aside: {
            if let from = row.from {
                Text(from).foregroundStyle(Look.needsYou.color).fixedSize()
                    .help("Couldn\u{2019}t refresh")
            }
        }
        if isOpen == true {
            Group {
                switch row.kind {
                case .merge: MergeLines(lines: row.lines, page: page)
                case .commits:
                    if let commits = page.files.newCommits {
                        NewCommitsView(commits: commits, page: page)
                    }
                case .replies:
                    RepliesView(
                        replies: page.waitingReplies, lines: row.lines, work: work, page: page)
                case .huginn: EmptyView()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(SoftLook.sideBar.color)
            .overlay(alignment: .bottom) { HairLine() }
        }
    }

    private var press: (() -> Void)? {
        if let fold { return { page.fold(fold) } }
        return row.goal.map { goal in { page.go(goal) } }
    }
}

// The lines in an open row, with a thin one between two of them. One that leads somewhere has a
// chevron and lights up under the pointer.
struct RowLine<Content: View>: View {
    var isFirst = false
    var press: (() -> Void)?
    @ViewBuilder let content: Content
    @State private var isOver = false

    var body: some View {
        Group {
            if let press {
                Button(action: press) { line }.buttonStyle(.plain).onHover { isOver = $0 }
            } else {
                line
            }
        }
        .background(isOver ? Look.hover.color : .clear)
        .overlay(alignment: .top) {
            if !isFirst { Look.rowLine.color.frame(height: 1).accessibilityHidden(true) }
        }
    }

    private var line: some View {
        HStack(spacing: PageRowLook.gap) { content }
            .padding(.leading, PageRowLook.inside)
            .padding(.trailing, PageRowLook.side)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
            .contentShape(.rect)
    }
}

private struct MergeLines: View {
    let lines: [OverviewRow.Line]
    let page: ReviewPage

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let problem {
                RowLine(isFirst: true) { problem }
            }
            ForEach(lines) { line in
                RowLine(
                    isFirst: problem == nil && line.id == lines.first?.id,
                    press: line.goal.map { goal in { page.go(goal) } }
                ) {
                    MergeLine(line: line)
                }
            }
        }
    }

    private var problem: ReadProblem? {
        if case .unread(let why)? = page.facts.head {
            return ReadProblem(
                page: page, text: "Couldn\u{2019}t load the merge status", detail: why)
        }
        guard page.facts.isHeadOld, let at = page.facts.head?.at else { return nil }
        return ReadProblem(page: page, text: "Couldn\u{2019}t refresh", from: at)
    }
}

private struct MergeLine: View {
    let line: OverviewRow.Line

    var body: some View {
        if let icon = line.icon {
            OverviewIconView(icon: icon, size: 14)
        } else {
            // Under the words of the others.
            Color.clear.frame(width: 14, height: 1)
        }
        words.fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityValue(state)
        if line.goal != nil { PageRowChevron() }
    }

    // One text, so a long detail goes on under what it's about.
    private var words: Text {
        guard line.icon != nil else {
            return Text(verbatim: line.text).foregroundStyle(SoftLook.second.color)
        }
        let text = Text(verbatim: line.text)
        guard let detail = line.detail else { return text }
        let more = Text(verbatim: detail).foregroundStyle(SoftLook.second.color)
        return Text("\(text)  \(more)")
    }

    private var state: String {
        if case .state(let state)? = line.icon { StateIcon.word(state) } else { "" }
    }
}

// MARK: - What's been said to you

private struct RepliesView: View {
    let replies: [OverviewRow.Reply]
    // One the list knows of, that couldn't be read here.
    let lines: [OverviewRow.Line]
    let work: AgentWork?
    let page: ReviewPage

    var body: some View {
        // The row says who it's from when that's only one.
        let isOne = Set(replies.map(\.author)).count == 1
        VStack(alignment: .leading, spacing: 0) {
            ForEach(replies) { reply in
                RowLine(isFirst: reply.id == replies.first?.id, press: { page.go(reply.goal) }) {
                    ReplyLine(reply: reply, hasName: !isOne, page: page)
                }
            }
            ForEach(lines) { line in
                RowLine(press: line.goal.map { goal in { page.go(goal) } }) {
                    MergeLine(line: line)
                }
            }
            if let address {
                RowLine {
                    Spacer(minLength: 0)
                    Button {
                        page.run(address)
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "terminal").accessibilityHidden(true)
                            Text(AgentText.button(address, work?.naming ?? .init()))
                        }
                    }
                    .buttonStyle(AgentButtonStyle(isSmall: true))
                }
            }
        }
    }

    // On your own, when the agent can take them on. Copilot's aren't among them.
    private var address: AgentAction? {
        guard let work, work.naming.hasComments, work.acts(.item(.handleNow)) else { return nil }
        return .item(.handleNow)
    }
}

private struct ReplyLine: View {
    let reply: OverviewRow.Reply
    let hasName: Bool
    let page: ReviewPage

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(verbatim: reply.place).font(OverviewLook.font(.name, .semibold))
                    .foregroundStyle(SoftLook.strong.color).truncationMode(.middle)
                if hasName { Text(verbatim: reply.author) }
                Text(ShortTime.age(reply.at, now: page.now, zone: page.zone)).fixedSize()
                if reply.isStarted { Text("Draft").fixedSize() }
            }
            .foregroundStyle(SoftLook.second.color)
            .lineLimit(1)
            Text(verbatim: reply.text).font(OverviewLook.font(.prose))
                .lineHeight(.exact(points: Look.Role.prose.line))
                .foregroundStyle(SoftLook.text.color)
                .lineLimit(3)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Reviewers

private struct ReviewersView: View {
    let page: ReviewPage

    var body: some View {
        let all = page.facts.talk?.value.map { Reviewer.all($0, viewer: page.viewer) } ?? []
        if !all.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                PartTitle("Reviewers").frame(height: 20).padding(.bottom, 8)
                ForEach(all) { one in
                    HStack(spacing: 16) {
                        Text(one.name).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                        if let commit = one.commit {
                            Text(commit).font(OverviewLook.font(.second))
                                .foregroundStyle(SoftLook.second.color)
                                .help("On \(commit), an earlier commit")
                        }
                        Text(one.says)
                            .foregroundStyle(
                                (one.wantsChanges ? Look.failed : SoftLook.second).color)
                    }
                    .frame(height: 26)
                    .accessibilityElement(children: .combine)
                }
            }
            .frame(maxWidth: 340, alignment: .leading)
            .padding(.top, 32)
        }
    }
}

// MARK: - Icons

struct OverviewIconView: View {
    let icon: OverviewIcon
    let size: CGFloat

    var body: some View {
        Group {
            switch icon {
            case .state(let state): StateIcon(state: state, size: size)
            case .badge(let badge): PRBadgeIcon(badge: badge, size: size)
            case .passed: StateIcon(state: .passed, size: size)
            case .talk: symbol("bubble.left", SoftLook.second)
            case .agent: symbol("terminal", Look.agent)
            case .branch: symbol("arrow.triangle.branch", Look.needsYou)
            case .clock: symbol("clock", SoftLook.second)
            case .commit:
                CommitMark().stroke(SoftLook.second.color, lineWidth: size * 0.09)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private func symbol(_ name: String, _ colour: TokenColour) -> some View {
        Image(systemName: name).font(.system(size: size * 0.82))
            .foregroundStyle(colour.color)
    }
}

// GitHub's own mark for a commit, a small ring on a line. The symbol of macOS has a ring that's
// nearly as wide as the line.
struct CommitMark: Shape {
    func path(in space: CGRect) -> Path {
        let (part, middle) = (space.width / 14, space.midY)
        var path = Path()
        path.addEllipse(
            in: CGRect(
                x: space.midX - 3 * part, y: middle - 3 * part, width: 6 * part, height: 6 * part))
        path.move(to: CGPoint(x: space.minX, y: middle))
        path.addLine(to: CGPoint(x: space.midX - 3 * part, y: middle))
        path.move(to: CGPoint(x: space.midX + 3 * part, y: middle))
        path.addLine(to: CGPoint(x: space.maxX, y: middle))
        return path
    }
}
