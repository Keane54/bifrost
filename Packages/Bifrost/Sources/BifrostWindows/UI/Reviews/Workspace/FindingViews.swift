// A finding of the agent, in the code and in Overview (docs/behaviour/review-window.md, "The
// agent's findings"). It says each time that it's the agent's and that nobody else sees it, so it's
// never taken for a comment on GitHub.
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
                    HStack(spacing: 9) {
                        AgentMark()
                        title(parts.title)
                        PrivateMark()
                        kind(saved)
                    }
                    about(saved, parts.text).padding(.leading, 24)
                }
                .writingLook()
            } else {
                let isOpen = findings.unfolded.contains(id)
                VStack(alignment: .leading, spacing: 0) {
                    CardLine {
                        findings.fold(id)
                    } what: {
                        AgentMark()
                        if isOpen {
                            title(parts.title)
                        } else {
                            Text(verbatim: parts.title ?? firstLine(parts.text))
                        }
                        Spacer(minLength: 0)
                        if !isOpen { PrivateMark() }
                        kind(saved)
                    }
                    .accessibilityHint(isOpen ? "Folds the finding" : "Opens the finding")
                    if isOpen {
                        about(saved, parts.text)
                            .padding(.leading, WritingLook.side + 24)
                            .padding(.trailing, WritingLook.end)
                            .padding(.bottom, WritingLook.padding)
                    }
                }
            }
        }
    }

    private func firstLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
    }

    private func title(_ title: String?) -> some View {
        Text(verbatim: title ?? "Agent\u{2019}s finding")
            .font(WritingLook.text(.name, .semibold)).foregroundStyle(Look.strong.color)
    }

    private func kind(_ saved: SavedFinding) -> some View {
        let kind = saved.finding.kind
        let colour =
            switch kind {
            case .bug: Look.failed
            case .minor: Look.needsYou
            case .nit: Look.second
            }
        return Text(AgentReviewText.kind(kind))
            .font(WritingLook.text(.second, .semibold)).foregroundStyle(colour.color)
            .fixedSize()
    }

    private func about(_ saved: SavedFinding, _ text: String) -> some View {
        let spot = findings.spot(saved)
        let why = findings.whyNot(saved)
        return VStack(alignment: .leading, spacing: WritingLook.space) {
            lines(saved, spot)
            Prose(text)
            HStack(spacing: 7) {
                if spot == .whole {
                    AddToSummary { findings.addToSummary(id) }.disabled(why != nil)
                } else {
                    Button("Add to draft") { findings.addToReview(id) }
                        .disabled(why != nil)
                        .help(WritingText.addToReviewTip)
                }
                Button("Dismiss") { findings.dismiss(id) }
                Spacer(minLength: 0)
                if !isInOverview { PrivateMark() }
            }
            .padding(.top, 2)
            if let why { SmallText(why) }
        }
    }

    // In the code it only says where it is when its line can't.
    @ViewBuilder private func lines(
        _ saved: SavedFinding, _ spot: LineSpot
    ) -> some View {
        let place = placed(spot) ?? saved.finding.place
        let isLost = spot == .changed || spot == .lost
        if spot == .whole { Text(AgentReviewText.isAboutAll).foregroundStyle(WritingLook.dim) }
        if let place, isInOverview || isLost || place.startLine != nil || place.side == .left {
            HStack(spacing: WritingLook.space) {
                Text(WritingText.place(place)).foregroundStyle(WritingLook.dim).help(place.path)
                if isInOverview, let place = placed(spot), page.files.row(place.path) != nil {
                    Button("View") {
                        findings.unfold(id)
                        page.section = .files
                        page.files.go(to: place, takesFocus: true)
                    }
                }
            }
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

// The agent wrote it.
struct AgentMark: View {
    var size = 14.0

    var body: some View {
        Image(systemName: "terminal").font(.system(size: size - 1))
            .foregroundStyle(Look.agent.color)
            .frame(width: size + 1, height: size)
            .accessibilityHidden(true)
    }
}

struct AddToSummary: View {
    // Instead of what the button does.
    var whyNot: String?
    let add: () -> Void
    private static let does =
        "Puts it after what\u{2019}s in your draft\u{2019}s summary, for you to edit"

    var body: some View {
        Button("Add to summary", action: add).help(whyNot ?? Self.does)
    }
}

// What the agent says about the whole of it. Its verdict is only something to read: the decision in
// the sheet is yours and starts empty.
private struct AgentSummaryView: View {
    let run: ReviewRun
    let findings: ReviewFindings

    var body: some View {
        VStack(alignment: .leading, spacing: WritingLook.space) {
            PrivateMark()
            Prose(AgentReviewText.verdict(run))
            if let note = findings.note {
                Text("Agent\u{2019}s note").font(WritingLook.text(.name, .semibold))
                Prose(note)
            }
            if let summary = findings.summary {
                Text("Agent\u{2019}s summary").font(WritingLook.text(.name, .semibold))
                Prose(summary)
                if findings.isInSummary {
                    Text(AgentReviewText.isInSummary).foregroundStyle(WritingLook.dim)
                } else {
                    let why = findings.whyNoSummary
                    AddToSummary { findings.addToSummary() }
                        .disabled(why != nil)
                    if let why { SmallText(why) }
                }
            }
        }
    }
}

// All of them, with what the agent is doing. Without an agent, or before it has been asked, there's
// nothing here.
struct FindingsView: View {
    let page: ReviewPage
    // The ones that are up already, as a point that takes you there.
    var elsewhere: Set<String> = []
    @State private var showsDismissed = false

    var body: some View {
        let findings = page.findings
        let (says, dismissed) = (findings.says, findings.dismissed)
        let open = findings.open.filter { !elsewhere.contains($0.id) }
        let run = findings.run
        if !says.isEmpty || run != nil {
            VStack(alignment: .leading, spacing: WritingLook.padding) {
                PartTitle("Agent\u{2019}s findings")
                ForEach(says, id: \.self) { Text($0) }
                if let run { AgentSummaryView(run: run, findings: findings) }
                ForEach(open) { FindingView(id: $0.id, page: page, isInOverview: true) }
                if !dismissed.isEmpty {
                    Button(showsDismissed ? "Hide dismissed" : "\(dismissed.count) dismissed") {
                        showsDismissed.toggle()
                    }
                    .buttonStyle(WordButtonStyle())
                    if showsDismissed {
                        ForEach(dismissed) { saved in
                            HStack(alignment: .firstTextBaseline, spacing: WritingLook.space) {
                                Text(verbatim: saved.current.body).lineLimit(2)
                                    .font(WritingLook.text(.note))
                                Button("Bring back") { findings.bringBack(saved.id) }
                            }
                        }
                    }
                }
            }
            .writingLook()
        }
    }
}
