// A finding of the agent in the code, and what it shares with the ones in Feedback (FindingRows,
// docs/behaviour/review-window.md, "Huginn's findings"). Its colour and icon say that it's the
// agent's, and beside it or over all of them it says that nobody else sees it, so it's never taken
// for a comment on GitHub.
import BifrostLook
import BifrostReviews
import SwiftUI

struct FindingView: View {
    let id: String
    let page: ReviewPage
    private var findings: ReviewFindings { page.findings }

    var body: some View {
        if let saved = findings.finding(id) {
            let parts = AgentReviewText.parts(saved.current.body)
            if saved.state == .dismissed {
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
                                .foregroundStyle(SoftLook.strong.color)
                        } else {
                            Text(verbatim: parts.title ?? AgentReviewText.firstLine(parts.text))
                        }
                        Spacer(minLength: 0)
                        if !isOpen { PrivateMark() }
                        KindText(kind: saved.finding.kind)
                        CardArrow(isOpen: isOpen)
                    }
                    .accessibilityHint(isOpen ? "Folds the finding" : "Opens the finding")
                    if isOpen {
                        HairLine()
                        about(saved, parts).inCard()
                    }
                }
            }
        }
    }

    // Without a title of its own, where it is says the most.
    private func title(_ saved: SavedFinding, _ title: String?) -> String {
        title ?? AgentReviewText.place(findings.place(saved))
    }

    private func about(
        _ saved: SavedFinding, _ parts: (title: String?, text: String)
    ) -> some View {
        let spot = findings.spot(saved)
        let why = findings.whyNot(saved)
        return VStack(alignment: .leading, spacing: WritingLook.space) {
            lines(saved, spot, hasTitle: parts.title != nil)
            if let standing = page.standing(saved) { SmallText(standing) }
            RaisedLink(saved: saved, page: page)
            if findings.box(id) != nil, page.section == .files {
                FindingBox(subject: id, findings: findings, page: page, whyNot: why)
            } else {
                Prose(parts.text)
                if saved.finding.kind == .bug, let rule = findings.rule(over: saved) {
                    RuleWords(name: "Matches rule", rule: rule)
                }
                buttons(why)
            }
            if let why { SmallText(why) }
        }
    }

    private func buttons(_ why: String?) -> some View {
        HStack(spacing: 7) {
            Button("Add to draft") { findings.add(id) }
                .buttonStyle(AgentButtonStyle(isSmall: true))
                .disabled(why != nil)
                .help(WritingText.addToReviewTip)
            Button("Edit") { findings.edit(id) }.help(WritingText.editFirstTip)
            if page.canDiscuss {
                Button("Discuss") { page.discuss(id) }.help(AgentText.discussTip)
            }
            Button("Dismiss") { findings.dismissInCode(id) }
            Spacer(minLength: 0)
            PrivateMark()
        }
        .padding(.top, 2)
    }

    // It only says where it is when its line can't, and never when its title does.
    @ViewBuilder private func lines(
        _ saved: SavedFinding, _ spot: LineSpot, hasTitle: Bool
    ) -> some View {
        let place = findings.place(saved)
        let isLost = spot == .changed || spot == .lost
        if hasTitle, isLost || place?.startLine != nil || place?.side == .left {
            Text(verbatim: AgentReviewText.place(place)).foregroundStyle(WritingLook.dim)
                .help(place?.path ?? "")
        }
        if isLost {
            Text(spot == .changed ? "Outdated" : "Written on \(findings.commit(of: saved))")
            if let lines = saved.lines {
                Text(verbatim: lines).font(WritingLook.code).foregroundStyle(WritingLook.dim)
                    .textSelection(.enabled)
            }
        }
    }
}

extension ReviewFindings {
    // Where it is now, or else where the agent saw it.
    func place(_ saved: SavedFinding) -> FindingPlace? {
        if case .placed(let place) = spot(saved) { place } else { saved.finding.place }
    }
}

extension ReviewPage {
    // What the agent says about it besides the finding: who has made the point already, or that it
    // no longer does.
    func standing(_ saved: SavedFinding) -> String? {
        if saved.isWithdrawn { return AgentReviewText.withdrawn }
        return saved.raised.map {
            let isYours = $0.login.lowercased() == viewer.lowercased()
            return AgentReviewText.raised(isYours ? "you" : $0.login)
        }
    }

    // To the conversation that has the point, here or else on GitHub.
    fileprivate func open(_ raised: RaisedPoint, _ openURL: OpenURLAction) {
        let talk = facts.talk?.value?.threads.first {
            $0.thread.comments.first?.url?.absoluteString == raised.url
        }
        if let talk { return go(.conversation(talk.thread.id)) }
        if let url = URL(string: raised.url), url.scheme == "https" { openURL(url) }
    }
}

struct RaisedLink: View {
    let saved: SavedFinding
    let page: ReviewPage
    @Environment(\.openURL) private var openURL

    var body: some View {
        if let raised = saved.raised {
            Button("Open conversation") { page.open(raised, openURL) }
        }
    }
}

enum FindingLook {
    // What's under a title starts where the title does.
    static let indent = 24.0
    // More than any space in a box, so it's clear where one ends.
    static let gap = 20.0
}

struct KindText: View {
    let kind: FindingKind
    var isQuiet = false

    var body: some View {
        let colour =
            switch kind {
            case .bug: Look.failed
            case .minor: Look.needsYou
            case .nit: SoftLook.second
            }
        Text(AgentReviewText.kind(kind))
            .font(WritingLook.text(.second, .semibold))
            .foregroundStyle((isQuiet ? SoftLook.second : colour).color)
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
                .foregroundStyle((isQuiet ? SoftLook.second : SoftLook.strong).color)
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
        let colour = author == .you ? SoftLook.second : Look.agent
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

// The agent wrote it.
struct AgentMark: View {
    var size = 14.0
    var isQuiet = false

    var body: some View {
        Image(systemName: "terminal").font(.system(size: size - 1))
            .foregroundStyle((isQuiet ? SoftLook.second : Look.agent).color)
            .frame(width: size + 1, height: size)
            .accessibilityHidden(true)
    }
}

// Your words for a finding or for the agent's summary, before it's in your draft.
struct FindingBox: View {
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
                .disabled(whyNot != nil || findings.text(subject).allSatisfy(\.isWhitespace))
                .help("Add to draft (\u{2318}\u{21a9})")
            Button("Cancel") { findings.cancel(subject) }.help("Undo your changes (Esc)")
        }
        .padding(.top, 2)
        SmallText(WritingText.audience)
    }

    private func add() { findings.add(subject) }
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
