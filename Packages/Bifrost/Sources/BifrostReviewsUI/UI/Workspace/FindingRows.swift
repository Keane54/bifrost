// What Huginn found, in Feedback (docs/behaviour/review-window.md, "Huginn's findings"): its
// heading with its menu, a row for each finding that opens in its place, and under those what the
// menu opens.
import BifrostLook
import BifrostReviews
import SwiftUI

struct FindingsView: View {
    let page: ReviewPage

    var body: some View {
        let (run, work) = (page.findings.run, page.agentWork)
        if page.showsHuginn {
            VStack(alignment: .leading, spacing: 10) {
                HuginnHead(page: page, work: work)
                says(run, work)
                if run != nil { rows }
                lists
            }
        }
    }

    // What became of the findings, and which commit they're about when there are newer ones.
    @ViewBuilder private func says(_ run: ReviewRun?, _ work: AgentWork?) -> some View {
        let findings = page.findings
        let isDone = run?.findings.isEmpty == false && findings.open.isEmpty
        let lines: [String] =
            run == nil
            ? (work?.icon == .waiting ? [work?.line] : []).compactMap(\.self)
            : [
                findings.says,
                isDone ? AgentReviewText.done(areInDraft: findings.areInDraft) : nil,
            ].compactMap(\.self)
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(lines, id: \.self) { AgentBoxText(text: $0, colour: SoftLook.second) }
            }
        }
    }

    @ViewBuilder private var rows: some View {
        let findings = page.findings
        let open = findings.open
        let summary = findings.isInSummary ? nil : findings.summary
        let reason = findings.run.flatMap(AgentReviewText.reason)
        if !open.isEmpty || summary != nil || findings.note != nil || reason != nil {
            VStack(alignment: .leading, spacing: 0) {
                HairLine()
                if let summary { SummaryRow(summary: summary, page: page) }
                if findings.note != nil || reason != nil {
                    NoteRow(reason: reason, note: findings.note, page: page)
                }
                ForEach(open) { saved in
                    FindingRow(saved: saved, isFirst: saved.id == open.first?.id, page: page)
                }
            }
        }
    }

    @ViewBuilder private var lists: some View {
        let findings = page.findings
        let open = page.openLists
        if open.contains(.dismissed) {
            HuginnList(title: "Dismissed", list: .dismissed) {
                ForEach(page.dismissed) { DismissedView(saved: $0, findings: findings) }
            }
        }
        if open.contains(.rules) {
            RulesView(page: page).padding(.top, 10).writingLook().id(HuginnListID.rules)
        }
        if open.contains(.unused) {
            HuginnList(title: "Unused", list: .unused) { UnusedView(page: page) }
        }
    }

    // What to scroll to for one of them.
    static func box(_ id: String) -> String { "finding-\(id)" }
}

// MARK: - The heading

extension ReviewPage {
    // Without a review there's still what it has to say, unless its card says that already.
    var showsHuginn: Bool {
        let work = agentWork
        return findings.run != nil || count(.unused) > 0 || (work != nil && work?.needsYou == nil)
    }

    // The ones you dismissed yourself come first.
    var dismissed: [SavedFinding] {
        let all = findings.dismissed
        return all.filter { !$0.isByRule } + all.filter(\.isByRule)
    }

    // How many each of them has.
    func count(_ list: HuginnListID) -> Int {
        switch list {
        case .dismissed: findings.dismissed.count
        case .rules: findings.rules.count
        case .unused: fixes.unused.count + questions.unused.count
        }
    }

    func isOpen(_ list: HuginnListID) -> Bool {
        list == .rules
            ? findings.ruling.showsRules : !talkFolds.isFolded(.list(list), usually: true)
    }

    func open(_ list: HuginnListID, _ isOpen: Bool) {
        if list == .rules {
            findings.ruling.showsRules = isOpen
        } else {
            talkFolds.start(pr)
            talkFolds.fold(.list(list), !isOpen)
        }
    }

    var openLists: Set<HuginnListID> {
        Set(HuginnListID.allCases.filter { isOpen($0) && count($0) > 0 })
    }
}

private struct HuginnHead: View {
    let page: ReviewPage
    let work: AgentWork?

    var body: some View {
        HStack(spacing: 10) {
            AgentMark()
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                PartTitle(AgentReviewText.heading(page.findings.run))
                let left = page.findings.open.count
                if left > 0 { second(AgentText.findings(left)) }
                if let says = work?.standing { second(says).help(work?.whyOff ?? work?.line ?? "") }
            }
            Spacer(minLength: 0)
            if page.findings.run != nil { PrivateMark() }
            menu
        }
        .lineLimit(1)
        .frame(minHeight: 24)
    }

    private func second(_ text: String) -> some View {
        Text(text).foregroundStyle(SoftLook.second.color)
    }

    @ViewBuilder private var menu: some View {
        let lists = HuginnListID.allCases.filter { page.count($0) > 0 }
        let menu = work.map { HuginnMenu(work: $0, page: page, section: .feedback) }
        if menu?.isEmpty == false || !lists.isEmpty {
            Menu {
                menu
                Section {
                    ForEach(lists, id: \.self) { list in
                        Toggle(name(list), isOn: isOpen(list)).badge(page.count(list))
                    }
                }
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 13))
            }
            .menuIndicator(.hidden)
            .menuStyle(.button)
            .buttonStyle(CardIconStyle())
            .help(AgentText.more)
            .accessibilityLabel(AgentText.more)
        }
    }

    private func name(_ list: HuginnListID) -> String {
        switch list {
        case .dismissed: "Dismissed"
        case .rules: "Rules"
        case .unused: "Unused"
        }
    }

    // The same item closes it.
    private func isOpen(_ list: HuginnListID) -> Binding<Bool> {
        Binding(get: { page.isOpen(list) }, set: { page.open(list, $0) })
    }
}

private struct HuginnList<Content: View>: View {
    let title: String
    let list: HuginnListID
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(OverviewLook.font(.name, .semibold))
                .foregroundStyle(SoftLook.strong.color)
                .id(list)
            content
        }
        .padding(.top, 10)
        .writingLook()
    }
}

// What Huginn made that nobody needs any more. The rest is in the conversations or in its card.
private struct UnusedView: View {
    let page: ReviewPage

    var body: some View {
        SmallText(RowText.unusedProposalsTip)
        ForEach(page.fixes.unused) { fix in
            HStack(spacing: 8) {
                Text(verbatim: FixText.name(fix.change.message)).lineLimit(1)
                    .foregroundStyle(SoftLook.second.color)
                Button("View fix") { page.open(fix: fix.id) }
            }
        }
        ForEach(page.questions.unused) { AgentPart(card: $0, page: page, isStray: true) }
    }
}

// MARK: - The rows

extension View {
    // What's in an open row, under its name, with a line at the left when it's the agent's.
    func inRow(_ line: TokenColour? = nil) -> some View {
        padding(EdgeInsets(top: 12, leading: PageRowLook.inside, bottom: 14, trailing: 12))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(SoftLook.sideBar.color)
            .overlay(alignment: .leading) {
                if let line { line.color.frame(width: 2).accessibilityHidden(true) }
            }
            .overlay(alignment: .bottom) { Look.hairline.color.frame(height: 1) }
            .writingLook()
    }
}

// Where a row is in the code. A long one is cut in the middle, so the title keeps some room.
struct RowPlace: View {
    let text: String
    let path: String

    var body: some View {
        Text(verbatim: text).foregroundStyle(SoftLook.second.color)
            .lineLimit(1).truncationMode(.middle)
            .layoutPriority(text.count <= 28 ? 2 : 1)
            .help(path)
    }
}

struct FindingRow: View {
    let saved: SavedFinding
    let isFirst: Bool
    let page: ReviewPage
    private var findings: ReviewFindings { page.findings }

    var body: some View {
        let hasBox = findings.box(saved.id) != nil
        // The title doesn't change under your hands while you type.
        let words = AgentReviewText.parts(hasBox ? saved.finding.body : saved.current.body)
        let place = findings.place(saved)
        let at = AgentReviewText.place(place)
        let kind = AgentReviewText.kind(saved.finding.kind)
        let standing = page.standing(saved)
        // A box you're typing in stays.
        let isOpen =
            hasBox || !page.talkFolds.isFolded(.finding(saved.id), usually: !isFirst)
        VStack(alignment: .leading, spacing: 0) {
            PageRow(
                name: words.title ?? at,
                summary: words.title == nil && !isOpen ? AgentReviewText.firstLine(words.text) : "",
                isOpen: isOpen
            ) {
                if !hasBox { page.talkFolds.fold(.finding(saved.id), isOpen) }
            } icon: {
                AgentMark()
            } aside: {
                if words.title != nil {
                    RowPlace(text: at, path: place?.path ?? "")
                }
                if let standing { SmallText(standing).fixedSize() }
                KindText(kind: saved.finding.kind)
            }
            .accessibilityLabel(
                [words.title, at, standing, kind].compactMap(\.self).joined(separator: ", "))
            // Not on the whole of it, as a scroll view doesn't find that.
            .id(FindingsView.box(saved.id))
            if isOpen { inside(words.text).inRow(Look.agent) }
        }
    }

    private func inside(_ text: String) -> some View {
        let (id, spot, why) = (saved.id, findings.spot(saved), findings.whyNot(saved))
        let hasBox = findings.box(id) != nil && page.section == .feedback
        return VStack(alignment: .leading, spacing: 10) {
            if spot == .changed {
                Text("Outdated")
            } else if spot == .lost {
                Text("Written on \(findings.commit(of: saved))")
            }
            RaisedLink(saved: saved, page: page)
            if !hasBox {
                Prose(text)
                if saved.finding.kind == .bug, let rule = findings.rule(over: saved) {
                    RuleWords(name: "Matches rule", rule: rule)
                }
            }
            code
            if hasBox {
                FindingBox(subject: id, findings: findings, page: page, whyNot: why)
            } else {
                buttons(spot, why)
            }
            if let why { SmallText(why) }
        }
    }

    // The lines as Huginn saw them. The file is read for which of them are new.
    @ViewBuilder private var code: some View {
        if let place = findings.place(saved), let text = saved.lines {
            HunkView(
                lines: HunkLine.of(place, text, in: page.files.wholeDiff(place.path)),
                marks: .agent
            )
            .background(SoftLook.field.color)
            .border(Look.hairline.color)
            // Nobody waits for it while another part of the window is in front.
            .task(id: page.section == .feedback ? page.files.comparisonID : nil) {
                if page.section == .feedback { page.files.heard(.needs(path: place.path)) }
            }
        }
    }

    private func buttons(_ spot: LineSpot, _ why: String?) -> some View {
        HStack(spacing: 8) {
            Button("Add to draft") { findings.add(saved.id) }
                .buttonStyle(AgentButtonStyle(isSmall: true))
                .disabled(why != nil)
                .help(WritingText.addToReviewTip)
            Button("Edit") {
                page.talkFolds.fold(.finding(saved.id), false)
                findings.edit(saved.id)
            }
            .help(WritingText.editFirstTip)
            if page.canDiscuss {
                Button("Discuss") { page.discuss(saved.id) }.help(AgentText.discussTip)
            }
            Button("Dismiss") { findings.dismiss(saved.id) }
            Spacer(minLength: 0)
            if case .placed(let place) = spot, page.isInCode(place) {
                Button("Open file") {
                    findings.unfold(saved.id)
                    _ = page.showInCode(place, .finding(saved.id))
                }
            }
        }
        .padding(.top, 2)
    }
}

// What Huginn would say on GitHub about the whole of it, until it's in your draft.
private struct SummaryRow: View {
    let summary: String
    let page: ReviewPage
    private var findings: ReviewFindings { page.findings }

    var body: some View {
        let isOpen =
            findings.box(nil) != nil || !page.talkFolds.isFolded(.summary, usually: true)
        VStack(alignment: .leading, spacing: 0) {
            PageRow(
                name: "Summary", summary: isOpen ? "" : AgentReviewText.firstLine(summary),
                isOpen: isOpen
            ) {
                if findings.box(nil) == nil { page.talkFolds.fold(.summary, isOpen) }
            } icon: {
                AgentMark()
            }
            if isOpen { inside.inRow(Look.agent) }
        }
    }

    private var inside: some View {
        let why = findings.whyNoSummary
        return VStack(alignment: .leading, spacing: 10) {
            if findings.box(nil) != nil, page.section == .feedback {
                FindingBox(subject: nil, findings: findings, page: page, whyNot: why)
            } else {
                Prose(summary)
                HStack(spacing: 8) {
                    Button("Add to draft") { findings.add(nil) }
                        .buttonStyle(AgentButtonStyle(isSmall: true))
                        .disabled(why != nil)
                        .help(WritingText.addToReviewTip)
                    Button("Edit") {
                        page.talkFolds.fold(.summary, false)
                        findings.edit(nil)
                    }
                    .help(WritingText.editFirstTip)
                }
                .padding(.top, 2)
            }
            if let why { SmallText(why) }
        }
    }
}

// What Huginn says to you alone: why the review came to that, and anything besides. The decision in
// the sheet is yours and starts empty.
private struct NoteRow: View {
    let reason: String?
    let note: String?
    let page: ReviewPage

    var body: some View {
        let isOpen = !page.talkFolds.isFolded(.note, usually: true)
        let text = [reason, note].compactMap(\.self).joined(separator: "\n\n")
        VStack(alignment: .leading, spacing: 0) {
            PageRow(
                name: "Private note", summary: isOpen ? "" : AgentReviewText.firstLine(text),
                isOpen: isOpen
            ) {
                page.talkFolds.fold(.note, isOpen)
            } icon: {
                AgentMark()
            }
            if isOpen { Prose(text).inRow(Look.agent) }
        }
    }
}
