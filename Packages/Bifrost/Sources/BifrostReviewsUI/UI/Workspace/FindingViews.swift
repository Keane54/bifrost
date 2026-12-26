// A finding of the agent, in the code and in Overview (docs/behaviour/review-window.md, "The
// agent's findings"). Its colour and icon say that it's the agent's, and beside it or over all of
// them it says that nobody else sees it, so it's never taken for a comment on GitHub.
import BifrostLook
import BifrostReviews
import SwiftUI

struct FindingView: View {
    let id: String
    let page: ReviewPage
    var isInOverview = false
    private var findings: ReviewFindings { page.findings }

    var body: some View {
        if let saved = findings.finding(id) {
            let parts = AgentReviewText.parts(saved.current.body)
            if isInOverview {
                VStack(alignment: .leading, spacing: WritingLook.space) {
                    AgentBoxHead(title: title(saved, parts.title), kind: saved.finding.kind)
                    about(saved, parts).padding(.leading, FindingLook.indent)
                }
                .agentBox()
                .writingLook()
            } else if saved.state == .dismissed {
                DismissedLine(id: id, page: page)
            } else {
                let isOpen = findings.unfolded.contains(id)
                VStack(alignment: .leading, spacing: 0) {
                    CardLine {
                        findings.fold(id)
                    } what: {
                        AgentMark()
                        if isOpen {
                            Text(verbatim: title(saved, parts.title))
                                .font(WritingLook.text(.name, .semibold))
                                .foregroundStyle(Look.strong.color)
                        } else {
                            Text(verbatim: parts.title ?? firstLine(parts.text))
                        }
                        Spacer(minLength: 0)
                        if !isOpen { PrivateMark() }
                        KindText(kind: saved.finding.kind)
                    }
                    .accessibilityHint(isOpen ? "Folds the finding" : "Opens the finding")
                    if isOpen {
                        about(saved, parts)
                            .padding(.leading, WritingLook.side + FindingLook.indent)
                            .padding(.trailing, WritingLook.end)
                            .padding(.bottom, WritingLook.padding)
                    }
                }
            }
        }
    }

    // Without a title of its own, where it is says the most.
    private func title(_ saved: SavedFinding, _ title: String?) -> String {
        title ?? AgentReviewText.place(place(saved))
    }

    private func place(_ saved: SavedFinding) -> FindingPlace? {
        placed(findings.spot(saved)) ?? saved.finding.place
    }

    private func firstLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
    }

    private func about(
        _ saved: SavedFinding, _ parts: (title: String?, text: String)
    ) -> some View {
        let spot = findings.spot(saved)
        let why = findings.whyNot(saved)
        return VStack(alignment: .leading, spacing: WritingLook.space) {
            lines(saved, spot, hasTitle: parts.title != nil)
            if findings.box(id) != nil, page.section == (isInOverview ? .overview : .files) {
                FindingBox(subject: id, findings: findings, page: page, whyNot: why)
            } else {
                Prose(parts.text)
                if saved.finding.kind == .bug, let rule = findings.rule(over: saved) {
                    RuleWords(name: "Matches rule", rule: rule)
                }
                buttons(spot, why)
            }
            if let why { SmallText(why) }
        }
    }

    private func buttons(_ spot: LineSpot, _ why: String?) -> some View {
        HStack(spacing: 7) {
            if isInOverview, let place = placed(spot), page.isInCode(place) {
                Button("View") {
                    findings.unfold(id)
                    _ = page.showInCode(place, .finding(id))
                }
            }
            Button("Add to draft") { findings.add(id) }
                .disabled(why != nil)
                .help(WritingText.addToReviewTip)
            Button("Edit") { findings.edit(id) }.help(WritingText.editFirstTip)
            if page.canDiscuss {
                Button("Discuss\u{2026}") { page.discuss(id) }.help(AgentText.discussTip)
            }
            Button("Dismiss") {
                if isInOverview { findings.dismiss(id) } else { findings.dismissInCode(id) }
            }
            Spacer(minLength: 0)
            if !isInOverview { PrivateMark() }
        }
        .padding(.top, 2)
    }

    // In the code it only says where it is when its line can't, and never when its title does.
    @ViewBuilder private func lines(
        _ saved: SavedFinding, _ spot: LineSpot, hasTitle: Bool
    ) -> some View {
        let place = place(saved)
        let isLost = spot == .changed || spot == .lost
        if hasTitle,
            isInOverview || isLost || place?.startLine != nil || place?.side == .left
        {
            Text(verbatim: AgentReviewText.place(place)).foregroundStyle(WritingLook.dim)
                .help(place?.path ?? "")
        }
        if isLost {
            Text(spot == .changed ? "Outdated" : "Written on \(commit)")
            if let lines = saved.lines {
                Text(verbatim: lines).font(WritingLook.code).foregroundStyle(WritingLook.dim)
                    .textSelection(.enabled)
            }
        }
    }

    private var commit: String { findings.run?.commit.short ?? "" }

    private func placed(_ spot: LineSpot) -> FindingPlace? {
        if case .placed(let place) = spot { place } else { nil }
    }
}

enum FindingLook {
    // What's under a title starts where the title does.
    static let indent = 24.0
    // More than any space in a box, so it's clear where one ends.
    static let gap = 20.0
}

private struct KindText: View {
    let kind: FindingKind
    var isQuiet = false

    var body: some View {
        let colour =
            switch kind {
            case .bug: Look.failed
            case .minor: Look.needsYou
            case .nit: Look.second
            }
        Text(AgentReviewText.kind(kind))
            .font(WritingLook.text(.second, .semibold))
            .foregroundStyle((isQuiet ? Look.second : colour).color)
            .fixedSize()
    }
}

// The first line in a box of the agent's: whose it is, what it's about, and how bad.
struct AgentBoxHead: View {
    let title: String
    var kind: FindingKind?
    var isQuiet = false
    var isByRule = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            AgentMark(isQuiet: isQuiet).alignmentGuide(.firstTextBaseline) { $0.height - 2 }
            Text(verbatim: title).font(WritingLook.text(.name, .semibold))
                .foregroundStyle((isQuiet ? Look.second : Look.strong).color)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if isByRule { SmallText("By rule").fixedSize() }
            if let kind { KindText(kind: kind, isQuiet: isQuiet) }
        }
    }
}

// Whose words a comment in your draft has.
struct AuthorTag: View {
    let author: DraftAuthor

    var body: some View {
        let colour = author == .you ? Look.second : Look.agent
        Text(author.rawValue).font(WritingLook.text(.note, .semibold)).lineLimit(1).fixedSize()
            .foregroundStyle(colour.color)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(colour.opacity(author == .edited ? 0 : 0.12).color)
            .overlay {
                Rectangle().strokeBorder(
                    colour.opacity(0.55).color,
                    style: StrokeStyle(lineWidth: 1, dash: author == .edited ? [3, 2] : []))
            }
    }
}

// The top of a comment of your draft in Overview.
struct DraftHead: View {
    let author: DraftAuthor
    let title: String
    var kind: FindingKind?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            AuthorTag(author: author)
            Text(verbatim: title).font(WritingLook.text(.name, .semibold))
                .foregroundStyle(Look.strong.color)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let kind { KindText(kind: kind, isQuiet: true) }
        }
    }
}

// The agent wrote it.
struct AgentMark: View {
    var size = 14.0
    var isQuiet = false

    var body: some View {
        Image(systemName: "terminal").font(.system(size: size - 1))
            .foregroundStyle((isQuiet ? Look.second : Look.agent).color)
            .frame(width: size + 1, height: size)
            .accessibilityHidden(true)
    }
}

// Your words for a finding or for the agent's summary, before it's in your draft.
private struct FindingBox: View {
    let subject: ReviewFindings.Subject
    let findings: ReviewFindings
    let page: ReviewPage
    let whyNot: String?

    var body: some View {
        // An open box can be asked to take the focus again, and then it has to hear of it.
        let _ = page.writing.focus
        WritingField(
            text: { findings.text(subject) },
            wantsFocus: { findings.box(subject).map { $0 == page.writing.focus } ?? false },
            label: "Comment", type: { findings.type(subject, $0) }, finish: add,
            close: { findings.cancel(subject) },
            tookFocus: { findings.box(subject).map(page.writing.tookFocus) }
        )
        .background(WritingLook.box)
        HStack(spacing: 7) {
            Button("Add to draft", action: add)
                .buttonStyle(WritingLook.mainButton)
                .disabled(whyNot != nil || findings.text(subject).allSatisfy(\.isWhitespace))
                .help("Add to draft (\u{2318}\u{21a9})")
            Button("Cancel") { findings.cancel(subject) }.help("Undo your changes (Esc)")
        }
        .padding(.top, 2)
        SmallText(WritingText.audience)
    }

    private func add() { findings.add(subject) }
}

// What the agent says about the whole of it, until it's in your draft.
private struct AgentSummaryView: View {
    let page: ReviewPage
    private var findings: ReviewFindings { page.findings }

    var body: some View {
        if let summary = findings.summary, !findings.isInSummary {
            box("Huginn\u{2019}s summary") {
                let why = findings.whyNoSummary
                if findings.box(nil) != nil, page.section == .overview {
                    FindingBox(subject: nil, findings: findings, page: page, whyNot: why)
                } else {
                    Prose(summary)
                    HStack(spacing: 7) {
                        Button("Add to draft") { findings.add(nil) }
                            .disabled(why != nil)
                            .help(WritingText.addToReviewTip)
                        Button("Edit") { findings.edit(nil) }.help(WritingText.editFirstTip)
                    }
                    .padding(.top, 2)
                }
                if let why { SmallText(why) }
            }
        }
        if let note = findings.note { box("Huginn\u{2019}s note") { Prose(note) } }
    }

    private func box(_ title: String, @ViewBuilder _ what: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: WritingLook.space) {
            AgentBoxHead(title: title)
            VStack(alignment: .leading, spacing: WritingLook.space, content: what)
                .padding(.leading, FindingLook.indent)
        }
        .agentBox()
    }
}

// One you've dismissed. It says enough to know which it was.
struct DismissedView: View {
    let saved: SavedFinding
    let findings: ReviewFindings

    var body: some View {
        let parts = AgentReviewText.parts(saved.current.body)
        let place = AgentReviewText.place(saved.finding.place)
        VStack(alignment: .leading, spacing: WritingLook.space) {
            AgentBoxHead(
                title: parts.title ?? place, kind: saved.finding.kind, isQuiet: true,
                isByRule: saved.isByRule)
            VStack(alignment: .leading, spacing: WritingLook.space) {
                if parts.title != nil { Text(verbatim: place) }
                Text(verbatim: parts.text).font(WritingLook.text(.note)).lineLimit(2)
                if let rule = saved.isByRule
                    ? findings.rule(over: saved) : findings.rule(from: saved.id)
                {
                    RuleWords(name: "Rule", rule: rule)
                }
                Button("Bring back") { findings.bringBack(saved.id) }.padding(.top, 2)
            }
            .foregroundStyle(WritingLook.dim)
            .padding(.leading, FindingLook.indent)
        }
        .agentBox(isQuiet: true)
    }
}

// All of them. Without an agent, or before it has been asked, there's nothing here.
struct FindingsView: View {
    let page: ReviewPage
    // The ones that are up already, as a point that takes you there.
    var elsewhere: Set<String> = []
    @State private var showsDismissed = false

    var body: some View {
        let findings = page.findings
        let dismissed = findings.dismissed.filter { !$0.isByRule }
            + findings.dismissed.filter(\.isByRule)
        let (rules, showsRules) = (findings.rules, findings.ruling.showsRules)
        let open = findings.open.filter { !elsewhere.contains($0.id) }
        if let run = findings.run {
            let isUp = page.agentWork?.says.contains(.findings) == true
            VStack(alignment: .leading, spacing: FindingLook.gap) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    PartTitle("Huginn\u{2019}s findings")
                    PrivateMark()
                }
                // The strip says which commit it's about and what the agent suggests, unless it has
                // something newer to say. It's only there to read: the decision in the sheet is
                // yours and starts empty.
                if !isUp || page.agentWork?.icon == .commit {
                    VStack(alignment: .leading, spacing: WritingLook.space) {
                        if !isUp, let about = findings.says {
                            Text(about).foregroundStyle(WritingLook.dim)
                        }
                        Prose(AgentReviewText.verdict(run))
                    }
                }
                AgentSummaryView(page: page)
                ForEach(open) { saved in
                    FindingView(id: saved.id, page: page, isInOverview: true)
                        .id(Self.box(saved.id))
                }
                if !dismissed.isEmpty || !rules.isEmpty {
                    HStack(spacing: 18) {
                        if !dismissed.isEmpty {
                            Button(
                                showsDismissed ? "Hide dismissed" : "\(dismissed.count) dismissed"
                            ) { showsDismissed.toggle() }
                        }
                        if !rules.isEmpty {
                            let count = rules.count == 1 ? "1 rule" : "\(rules.count) rules"
                            Button(showsRules ? "Hide rules" : count) {
                                findings.ruling.showsRules.toggle()
                            }
                        }
                    }
                    .buttonStyle(WordButtonStyle())
                    if showsDismissed {
                        ForEach(dismissed) { DismissedView(saved: $0, findings: findings) }
                    }
                    if showsRules, !rules.isEmpty { RulesView(page: page).id("rules") }
                }
            }
            .writingLook()
        }
    }

    // What to scroll to for one of them.
    static func box(_ id: String) -> String { "finding-\(id)" }
}
