// Overview of the review window: what there is to do, what stands in the way of a merge, what it's
// about, and what's been said (docs/behaviour/review-window.md, "Overview").
import AppKit
import BifrostLook
import BifrostReviews
import SwiftUI

// The measurements of Overview and Checks, in points.
@MainActor
enum OverviewLook {
    static let gap: CGFloat = 44
    static let top: CGFloat = 20
    static let aside: CGFloat = 236
    // From here the side has a column of its own, and from the next one the description has too.
    static let wide: CGFloat = 780
    static let widest: CGFloat = 1240
    static let icon: CGFloat = 16
    static let iconGap: CGFloat = 15

    // The width of the description in a wide window. What there is to do has more, as it has the
    // buttons.
    static func reading(_ width: CGFloat) -> CGFloat {
        ((min(width, 1480) - 80 - gap * 2 - aside) * 0.425).rounded()
    }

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
            GeometryReader { space in
                ScrollViewReader { scroll in
                    ScrollView {
                        content(row, width: space.size.width) { go($0, scroll) }
                            .font(OverviewLook.font(.name))
                            .foregroundStyle(Look.text.color)
                            .frame(maxWidth: .infinity)
                    }
                    // What you go to stops this far under the top.
                    .contentMargins(.top, OverviewLook.top, for: .scrollContent)
                    // A line of the panel led here.
                    .onChange(of: page.wanted, initial: true) {
                        guard let goal = page.wanted else { return }
                        page.wanted = nil
                        go(goal, scroll)
                    }
                    .onChange(of: page.talkFolds.current) {
                        guard let id = page.talkFolds.current else { return }
                        scroll.scrollTo(id.text, anchor: .top)
                    }
                }
            }
            .onAppear { page.talkFolds.start(row.id) }
            // Another pull request starts at the top, with nothing opened.
            .id(row.id)
            // The number of files that are left needs the comparison.
            .task(id: row.id) { page.files.loadSoon() }
        } else if let pr = page.pr, page.list.phase == .on {
            KeptTextView(page: page, pr: pr).id(pr)
        } else {
            EmptyPage()
        }
    }

    @ViewBuilder
    private func content(
        _ row: PRQueueRow, width: CGFloat, go: @escaping (OverviewPoint.Goal) -> Void
    ) -> some View {
        let (points, agent) = (page.points, page.agentWork)
        if width >= OverviewLook.widest {
            VStack(alignment: .leading, spacing: 22) {
                OverviewHead(row: row, page: page).frame(maxWidth: 1180, alignment: .leading)
                AgentSection(work: agent, page: page)
                HStack(alignment: .top, spacing: OverviewLook.gap) {
                    VStack(alignment: .leading, spacing: 26) {
                        PointsView(points: points, page: page, go: go)
                        work(points)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 26) {
                        DescriptionView(page: page, isShort: false)
                        TalksView(page: page)
                    }
                    .frame(width: OverviewLook.reading(width), alignment: .leading)
                    AsideView(page: page).frame(width: OverviewLook.aside)
                }
            }
            .padding(EdgeInsets(top: 28 - OverviewLook.top, leading: 40, bottom: 60, trailing: 40))
            .frame(maxWidth: 1480)
        } else {
            let isWide = width >= OverviewLook.wide
            let layout =
                isWide
                ? AnyLayout(HStackLayout(alignment: .top, spacing: OverviewLook.gap))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: 22))
            layout {
                VStack(alignment: .leading, spacing: 26) {
                    OverviewHead(row: row, page: page)
                    AgentSection(work: agent, page: page)
                    // Yours is about what's left to do, and another's about what it's for.
                    if row.isYours {
                        PointsView(points: points, page: page, go: go)
                        DescriptionView(page: page, isShort: false)
                    } else {
                        DescriptionView(page: page, isShort: true)
                        PointsView(points: points, page: page, go: go)
                    }
                    work(points)
                    TalksView(page: page)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                AsideView(page: page).frame(width: isWide ? OverviewLook.aside : nil)
            }
            .padding(EdgeInsets(top: 26 - OverviewLook.top, leading: 32, bottom: 60, trailing: 32))
            .frame(maxWidth: 1080)
        }
    }

    // What isn't a point: your draft, what the agent found, and the folders of a large one.
    @ViewBuilder private func work(_ points: [OverviewPoint]) -> some View {
        // A point that takes you to one in the code is enough.
        let elsewhere = points.flatMap { [$0.goal] + $0.lines.map(\.goal) }.compactMap {
            goal -> String? in
            guard case .finding(let id)? = goal, page.isInCode(finding: id) else { return nil }
            return id
        }
        UnusedFixesView(page: page)
        DraftView(page: page).id("draft")
        FindingsView(page: page, elsewhere: Set(elsewhere)).id("findings")
        FoldersView(page: page)
    }

    private func go(_ goal: OverviewPoint.Goal, _ scroll: ScrollViewProxy) {
        switch goal {
        case .review: page.section = .files
        case .sinceReview:
            page.files.showSinceReview()
            page.section = .files
        case .commit(let id):
            if let commit = page.steps.list.first(where: { $0.id == id }) {
                page.show(commit: commit)
            }
        case .conversation(let id): show(id, scroll)
        case .answer(let id):
            show(id, scroll)
            page.writing.reply(to: id)
        case .comment(let id): show(id, scroll)
        case .fix(let id): page.fixes.open(id)
        case .held(let id):
            page.reveal(id.place)
            // A little of what it's about stays above it.
            Task { scroll.scrollTo(id.box, anchor: UnitPoint(x: 0.5, y: 0.3)) }
        case .finding(let id):
            guard !page.showInCode(goal) else { break }
            let isThere = page.findings.open.contains { $0.id == id }
            scroll.scrollTo(isThere ? FindingsView.box(id) : "findings", anchor: .top)
        case .draft:
            if !page.showInCode(goal) { scroll.scrollTo("draft", anchor: .top) }
        case .findings: scroll.scrollTo("findings", anchor: .top)
        case .checks: page.section = .checks
        case .merge: page.merge.openPage()
        case .updateBranch: page.updateBranch()
        case .github: page.pr.map { page.links.openOnGitHub?($0) }
        case .questions:
            guard let next = page.nextQuestion else { break }
            page.questions.ask(next)
            show(next.place, scroll)
        case .session: page.openSession()
        case .submit: page.submitReview()
        }
    }

    private func show(_ id: NodeID, _ scroll: ScrollViewProxy) {
        if !page.showInCode(id) { show(id.text, scroll) }
    }

    private func show(_ id: String, _ scroll: ScrollViewProxy) {
        page.reveal(id)
        // It's only there after the next drawing.
        Task { scroll.scrollTo(id, anchor: .top) }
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
        }
        .foregroundStyle(Look.second.color)
        .multilineTextAlignment(.center)
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - The top

private struct OverviewHead: View {
    let row: PRQueueRow
    let page: ReviewPage

    var body: some View {
        let head = page.facts.head?.value?.read
        VStack(alignment: .leading, spacing: 10) {
            Text(row.title).font(OverviewLook.font(.title)).tracking(Look.Role.title.tracking)
                .lineHeight(.exact(points: Look.Role.title.line))
                .foregroundStyle(Look.strong.color)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
            // On as few lines as it takes, so a branch is only cut when it's longer than a line.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { who(head); branch(head); latest(head); size }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 14) { who(head); branch(head); latest(head) }
                    size
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 14) { who(head); branch(head) }
                    HStack(spacing: 14) { latest(head); size }
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 14) { who(head) }
                    branch(head)
                    HStack(spacing: 14) { latest(head); size }
                }
            }
            .font(OverviewLook.font(.name))
            .tracking(Look.Role.name.tracking)
            .foregroundStyle(Look.second.color)
            .lineLimit(1)
            .textSelection(.enabled)
        }
    }
}

extension OverviewHead {
    @ViewBuilder private func who(_ head: HeadRead?) -> some View {
        // The list knows it too, so it's there before the pull request itself is read.
        PRBadgeView(badge: PRBadge(head?.state ?? row.state, isDraft: page.ready.isDraft))
        Text(row.isYours ? "You" : row.author).font(OverviewLook.font(.name))
            .foregroundStyle(Look.text.color)
    }

    @ViewBuilder private func branch(_ head: HeadRead?) -> some View {
        if let head {
            Text("\(head.headRef) \u{2192} \(head.baseRef)").truncationMode(.middle)
                .help("\(head.headRef) into \(head.baseRef)")
                .accessibilityLabel("\(head.headRef) into \(head.baseRef)")
        }
    }

    @ViewBuilder private func latest(_ head: HeadRead?) -> some View {
        if let head { Text("latest \(head.head.short)").fixedSize() }
        if let total = page.files.left?.all.total, total > 0 {
            Text(total == 1 ? "1 file" : "\(total) files").fixedSize()
        }
    }

    private var size: some View { SizeText(size: row.size).fixedSize() }
}

// MARK: - What there is to do

private struct PointsView: View {
    let points: [OverviewPoint]
    let page: ReviewPage
    let go: (OverviewPoint.Goal) -> Void

    var body: some View {
        // One main button in a view at most.
        let main = points.first { $0.button != nil }?.id
        VStack(alignment: .leading, spacing: 0) {
            if !points.isEmpty {
                HairLine()
                ForEach(points) { point in
                    if point.id != points.first?.id {
                        HairLine().padding(.leading, OverviewLook.icon + OverviewLook.iconGap)
                    }
                    PointView(point: point, isMain: point.id == main, page: page, go: go)
                }
                HairLine()
            }
            let ready = page.ready
            if ready.button != nil || ready.note != nil || ready.message != nil {
                Grid(alignment: .leading, horizontalSpacing: 0) { ReadyRow(page: page) }
                    .padding(.top, 12)
            }
        }
    }
}

private struct PointView: View {
    let point: OverviewPoint
    let isMain: Bool
    let page: ReviewPage
    let go: (OverviewPoint.Goal) -> Void

    var body: some View {
        if let fold = point.fold {
            FoldedPoint(
                point: point, isFolded: page.talkFolds.isFolded(fold, usually: true),
                isMain: isMain, page: page, go: go
            ) {
                page.fold(fold)
            }
        } else {
            whole
        }
    }

    private var whole: some View {
        HStack(alignment: .top, spacing: OverviewLook.iconGap) {
            PointIcon(icon: point.icon, size: OverviewLook.icon).padding(.top, 1)
            VStack(alignment: .leading, spacing: 1) {
                PointHead(name: point.name, at: point.at, isNew: point.isNew, page: page)
                if let text = point.text, !text.isEmpty {
                    PointText(text: text, lines: point.commits == nil ? 2 : nil)
                }
                // Under what was said, so a long path leaves the name whole.
                if let place = point.place, let goal = point.placeGoal {
                    PointPlace(place: place) { go(goal) }
                }
                if !point.lines.isEmpty {
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(point.lines) { PointLine(line: $0, go: go) }
                    }
                    .padding(.top, 5)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let button = point.button, let goal = point.goal {
                Button(button) { go(goal) }
                    .buttonStyle(
                        LookButtonStyle(style: QueueLook.style, main: isMain, small: !isMain))
            }
        }
        .padding(.top, 11)
        .padding(.bottom, 12)
    }
}

// What it is and when.
private struct PointHead: View {
    let name: String
    let at: Date?
    let isNew: Bool
    let page: ReviewPage

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(name).font(OverviewLook.font(.name, .semibold))
                .foregroundStyle(Look.strong.color)
                .lineLimit(2)
            if let at {
                Text(ShortTime.text(at, now: page.now, zone: page.zone))
                    .foregroundStyle(Look.second.color).fixedSize()
            }
            if isNew {
                Text("New").font(OverviewLook.font(.second, .semibold))
                    .foregroundStyle(Look.new.color).fixedSize()
            }
        }
        .tracking(Look.Role.name.tracking)
    }
}

private struct PointText: View {
    let text: String
    let lines: Int?

    var body: some View {
        Text(verbatim: text).font(OverviewLook.font(.note))
            .lineHeight(.exact(points: Look.Role.note.line))
            .foregroundStyle(Look.second.color)
            .lineLimit(lines)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct PointPlace: View {
    let place: String
    let go: () -> Void

    var body: some View {
        Button(place, action: go).buttonStyle(QuietLink())
            .tracking(Look.Role.name.tracking).lineLimit(1)
            .truncationMode(.middle)
    }
}

// A point that's a list: one line with its buttons on it, and a click anywhere else on the line
// opens it.
private struct FoldedPoint: View {
    let point: OverviewPoint
    let isFolded: Bool
    let isMain: Bool
    let page: ReviewPage
    let go: (OverviewPoint.Goal) -> Void
    let fold: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: OverviewLook.iconGap) {
                PointIcon(icon: point.icon, size: OverviewLook.icon).padding(.top, 4)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        head
                        from.fixedSize()
                        Spacer(minLength: 8)
                        buttons
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        head
                        from
                        buttons
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 24)
            }
            .padding(.top, 8)
            .padding(.bottom, isFolded ? 9 : 6)
            .contentShape(.rect)
            .onTapGesture(perform: fold)
            if !isFolded {
                list.padding(.leading, OverviewLook.icon + OverviewLook.iconGap)
                    .padding(.bottom, 12)
            }
        }
    }

    private var head: some View {
        HStack(spacing: 7) {
            FoldArrow(isFolded: isFolded, what: point.name, fold: fold)
            PointHead(name: point.name, at: point.at, isNew: point.isNew, page: page)
        }
    }

    @ViewBuilder private var from: some View {
        if !point.said.isEmpty, let text = point.text {
            Text(verbatim: text).font(OverviewLook.font(.note))
                .foregroundStyle(Look.second.color).lineLimit(1)
        }
    }

    private var buttons: some View {
        HStack(spacing: 8) {
            if let button = point.button, let goal = point.goal {
                Button(button) { go(goal) }
                    .buttonStyle(
                        LookButtonStyle(style: QueueLook.style, main: isMain, small: !isMain))
            }
            if let list = point.commits?.list, list.count > 1, let first = list.first {
                Button("One by one") { go(.commit(first.id)) }
                    .buttonStyle(LookButtonStyle(style: QueueLook.style, small: !isMain))
                    .help("Start with the oldest and step through them")
            }
        }
        .fixedSize()
    }

    @ViewBuilder private var list: some View {
        if let commits = point.commits {
            VStack(alignment: .leading, spacing: 6) {
                if let text = point.text { PointText(text: text, lines: nil) }
                NewCommitsView(commits: commits, page: page, go: go)
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(point.said) { said in
                    HairLine()
                    SaidPoint(said: said, page: page, go: go)
                }
            }
        }
    }
}

private struct SaidPoint: View {
    let said: OverviewPoint.Said
    let page: ReviewPage
    let go: (OverviewPoint.Goal) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: OverviewLook.iconGap) {
            VStack(alignment: .leading, spacing: 1) {
                PointHead(name: said.name, at: said.at, isNew: said.isNew, page: page)
                PointText(text: said.text, lines: 2)
                if let place = said.place { PointPlace(place: place) { go(said.goal) } }
                ForEach(said.lines) { PointLine(line: $0, go: go).padding(.top, 3) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("View") { go(said.goal) }
                .buttonStyle(LookButtonStyle(style: QueueLook.style, small: true))
        }
        .padding(.vertical, 9)
    }
}

private struct PointLine: View {
    let line: OverviewPoint.Line
    let go: (OverviewPoint.Goal) -> Void

    private var name: Text {
        Text(verbatim: line.name).font(OverviewLook.font(.name, .semibold))
            .tracking(Look.Role.name.tracking)
            .foregroundStyle(Look.text.color)
    }

    var body: some View {
        Button {
            go(line.goal)
        } label: {
            HStack(alignment: .top, spacing: 8) {
                PointIcon(icon: line.icon, size: 14).padding(.top, 2)
                // One text, so a long one goes on under the name.
                Text("\(name)  \(Text(verbatim: line.text).font(OverviewLook.font(.note)))")
                    .foregroundStyle(Look.second.color).lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            .padding(.vertical, 3)
            .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(QuietLink(isPlain: true))
    }
}

struct PointIcon: View {
    let icon: OverviewPoint.Icon
    let size: CGFloat

    var body: some View {
        Group {
            switch icon {
            case .failed: StateIcon(state: .failed, size: size)
            case .running: StateIcon(state: .running, size: size)
            case .passed: StateIcon(state: .passed, size: size)
            case .talk: symbol("bubble.left", Look.second)
            case .eye: symbol("eye", Look.asked)
            case .fix: symbol("wrench.adjustable", Look.agent)
            case .reply: symbol("bubble.left", Look.agent)
            case .edit: symbol("square.and.pencil", Look.agent)
            case .agent: symbol("terminal", Look.agent)
            case .merge: symbol("arrow.triangle.merge", Look.asked)
            case .branch: symbol("arrow.triangle.branch", Look.needsYou)
            case .conflict: symbol("arrow.triangle.branch", Look.failed)
            case .clock: symbol("clock", Look.second)
            case .commit: symbol("circle.and.line.horizontal", Look.second)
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

// Text that takes you somewhere: it's underlined under the pointer.
struct QuietLink: ButtonStyle {
    // The whole line lights up instead.
    var isPlain = false
    // It stands by itself under a text, where nothing else says that it's a link.
    var isUnderlined = false

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, isPlain: isPlain, isUnderlined: isUnderlined)
    }

    private struct Face: View {
        let configuration: Configuration
        let isPlain: Bool
        let isUnderlined: Bool
        @State private var isPointed = false

        var body: some View {
            configuration.label
                .foregroundStyle(
                    isPointed
                        ? Look.strong.color : isUnderlined ? Look.text.color : Look.second.color
                )
                .underline(isUnderlined || isPointed && !isPlain)
                .background(isPointed && isPlain ? Look.hover.color : .clear)
                .contentShape(.rect)
                .onHover { isPointed = $0 }
        }
    }
}

// MARK: - The side

private struct AsideView: View {
    let page: ReviewPage

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            requirements
            if let talk = page.facts.talk?.value {
                let reviewers = Reviewer.all(talk, viewer: page.viewer)
                if !reviewers.isEmpty { part("Reviewers") { list(reviewers) } }
            }
        }
        .tracking(Look.Role.name.tracking)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var requirements: some View {
        switch page.facts.head {
        case nil: Text("Loading merge status\u{2026}").foregroundStyle(Look.second.color)
        case .unread(let why):
            ReadProblem(page: page, text: "Couldn\u{2019}t load the merge status", detail: why)
        case .whole(_, let at), .part(_, let at):
            let needs = page.needs
            if page.facts.isHeadOld {
                ReadProblem(page: page, text: "Couldn\u{2019}t refresh", from: at)
            }
            if !needs.isEmpty {
                part("Merge requirements") { ForEach(needs) { NeedView(need: $0, page: page) } }
            }
            if page.branchOffer == .offered || page.branchNote != nil {
                Grid(alignment: .leading, horizontalSpacing: 0) { BranchUpdateRow(page: page) }
            }
        }
    }

    private func list(_ reviewers: [Reviewer]) -> some View {
        ForEach(reviewers) { one in
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(one.name).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Text([one.says, one.commit].compactMap(\.self).joined(separator: " "))
                    .foregroundStyle(Look.second.color)
                    .fixedSize()
                    .help(one.commit.map { "On \($0), an earlier commit" } ?? "")
            }
            .frame(minHeight: 24)
            .accessibilityElement(children: .combine)
        }
    }

    private func part(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(OverviewLook.font(.name, .semibold))
                .foregroundStyle(Look.second.color)
                // The first one is on the line of the title beside it.
                .frame(height: Look.Role.title.line)
                .padding(.bottom, 2)
                .accessibilityAddTraits(.isHeader)
            content()
        }
    }
}

private struct NeedView: View {
    let need: MergeNeed
    let page: ReviewPage

    var body: some View {
        if need.opensChecks {
            Button {
                page.section = .checks
            } label: {
                line
            }
            .buttonStyle(.plain)
            .help("Show the checks")
        } else {
            line
        }
    }

    private var line: some View {
        HStack(alignment: .top, spacing: 8) {
            StateIcon(state: need.state).padding(.top, 2)
            VStack(alignment: .leading, spacing: 0) {
                Text(need.text).fixedSize(horizontal: false, vertical: true)
                if let detail = need.detail {
                    Text(detail).foregroundStyle(Look.second.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityValue(StateIcon.word(need.state))
    }
}

// MARK: - What it's about

private struct DescriptionView: View {
    let page: ReviewPage
    let isShort: Bool
    @State private var isOpen = false

    private static let shortLines = 3

    var body: some View {
        let all = (page.facts.talk?.value?.body ?? "").replacing("\r\n", with: "\n")
        let own = PRText.body(all)
        let isFolded = isShort && !isOpen
        // What it's for is in the first paragraph, and the lists and tables can wait.
        // One that lost some of its code isn't in the text any more.
        let lead = isFolded ? PRText.lead(own).flatMap { all.contains($0) ? $0 : nil } : nil
        let text = lead ?? all
        if !own.isEmpty {
            VStack(alignment: .leading, spacing: 7) {
                if !isShort { PartTitle("Description") }
                Prose(text, lines: isFolded ? Self.shortLines : nil, hidesHints: true)
                    .frame(maxWidth: 760, alignment: .leading)
                if isShort, isOpen || isMore(than: text, of: own) {
                    Button(isOpen ? "Show less" : "Show more") { isOpen.toggle() }
                        .buttonStyle(QuietLink(isUnderlined: true))
                }
            }
        }
    }

    private func isMore(than text: String, of own: String) -> Bool {
        PRText.body(text) != own
            || Prose.isLong(text, lines: Self.shortLines, hidesHints: true)
    }
}

// The fixes nobody needs any more. The others are points.
private struct UnusedFixesView: View {
    let page: ReviewPage

    var body: some View {
        let unused = page.fixes.unused
        if !unused.isEmpty {
            DisclosureGroup(unused.count == 1 ? "1 unused fix" : "\(unused.count) unused fixes") {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(unused) { fix in
                        HStack(spacing: 8) {
                            Text(verbatim: FixText.name(fix.change.message)).lineLimit(1)
                                .foregroundStyle(Look.second.color)
                            Button("View fix") { page.fixes.open(fix.id) }
                                .buttonStyle(LookButtonStyle(style: QueueLook.style, small: true))
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 6)
            }
        }
    }
}

private struct FoldersView: View {
    let page: ReviewPage

    var body: some View {
        let rows = page.files.allRows
        if rows.count >= FolderCount.least {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    PartTitle("Files by folder")
                    // About the same comparison as the files under it.
                    if let left = page.files.leftNow {
                        Text(left.whole).foregroundStyle(Look.second.color)
                            .help(page.files.leftTip)
                    }
                }
                .padding(.bottom, 4)
                ForEach(FolderCount.all(rows)) { folder in
                    HairLine()
                    Button {
                        page.section = .files
                        page.files.go(to: folder.first)
                    } label: {
                        HStack(spacing: OverviewLook.iconGap) {
                            ViewedIcon(
                                state: folder.viewed == folder.files ? .viewed : .notViewed)
                            Text(folder.folder ?? "Top folder").lineLimit(1)
                            Spacer(minLength: 0)
                            Text(folder.files == 1 ? "1 file" : "\(folder.files) files")
                                .foregroundStyle(Look.second.color)
                            SizeText(added: folder.added, removed: folder.removed)
                        }
                        .font(OverviewLook.font(.name))
                        .frame(height: 32)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help("\(folder.viewed) of \(folder.files) viewed")
                }
            }
        }
    }
}
