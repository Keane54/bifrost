// Checks of the review window: what failed first, then what still runs, and what passed or was
// skipped folded away (docs/behaviour/review-window.md, "Checks").
import AppKit
import BifrostLook
import BifrostReviews
import SwiftUI

struct ChecksView: View {
    let page: ReviewPage

    var body: some View {
        if page.pr == nil {
            EmptyPage()
        } else {
            ScrollView {
                ChecksContent(page: page)
                    .frame(maxWidth: OverviewLook.column, alignment: .leading)
                    .padding(EdgeInsets(top: 28, leading: 24, bottom: 60, trailing: 24))
                    .frame(maxWidth: .infinity)
            }
            // Another pull request starts at the top, with everything folded.
            .id(page.pr)
            .task(id: page.suggestion.failure) { await page.suggestion.look() }
            .onChange(of: page.logs.jobs, initial: true) { page.logs.look() }
            .task(id: page.rerun.failure) { await page.rerun.look() }
            // This view is still there while another one shows, so it has to ask.
            .task(id: page.showsChecks ? page.rerun.unsettled : nil) {
                if page.showsChecks { await page.rerun.settle() }
            }
            // The files say where in the pull request the reason of a log is.
            .task(id: page.logs.jobs.isEmpty) {
                if !page.logs.jobs.isEmpty { page.files.loadOnce() }
            }
            .onChange(of: page.files.changes) { page.logs.place() }
        }
    }
}

struct ChecksContent: View {
    let page: ReviewPage
    // The ones that passed and the skipped ones are only a number until you want them.
    @State private var open: Set<HeadCheck.Folded> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .font(OverviewLook.font(.name))
            .tracking(Look.Role.name.tracking)
            .foregroundStyle(SoftLook.text.color)
    }

    @ViewBuilder
    private var content: some View {
        switch page.facts.head {
        case nil: LoadingText()
        case .unread(let why):
            ReadProblem(page: page, text: "Couldn\u{2019}t load checks", detail: why)
        case .whole(let head, let at), .part(let head, let at):
            let checks = head.read.checks
            if page.facts.isHeadOld {
                ReadProblem(page: page, text: "Couldn\u{2019}t refresh", from: at)
                    .padding(.bottom, 14)
            }
            let listed = page.listedChecks
            // The buttons go under the words before those have to be cut.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    heading(checks, listed, head.read.head)
                    Spacer(minLength: 0)
                    buttons
                }
                VStack(alignment: .leading, spacing: 10) {
                    heading(checks, listed, head.read.head)
                    buttons
                }
            }
            RerunLines(page: page)
            AgentFixLine(page: page)
            if let listed {
                if let from = listed.detail { Text(from).foregroundStyle(SoftLook.second.color) }
                ReadProblem(page: page, text: "Couldn\u{2019}t load checks").padding(.top, 14)
            }
            // The ones of another commit would say something about this one.
            if checks.onHead { list(checks) }
        }
    }

    private func heading(
        _ checks: HeadChecks, _ listed: MergeNeed?, _ commit: CommitID
    ) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(listed?.text ?? PRText.checks(checks))
                .font(OverviewLook.font(.heading)).tracking(Look.Role.heading.tracking)
                .foregroundStyle(SoftLook.strong.color)
            if listed == nil, let running = CheckText.alsoRunning(checks) {
                Text(running).foregroundStyle(SoftLook.second.color)
            }
        }
        .fixedSize()
        .frame(minHeight: 24)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .help("On commit \(commit.short)")
    }

    private var buttons: some View {
        HStack(spacing: 10) {
            RerunButton(page: page)
            AgentFixButton(page: page)
        }
    }

    // MARK: - The rows

    @ViewBuilder
    private func list(_ checks: HeadChecks) -> some View {
        let sorted = PRText.sorted(checks.checks)
        let failed = sorted.filter(\.isFailed)
        let others = sorted.filter { !$0.isFailed && $0.folded == nil }
        VStack(alignment: .leading, spacing: 0) {
            if !sorted.isEmpty { HairLine() }
            ForEach(failed.indices, id: \.self) { index in
                if let job = failed[index].job {
                    FailedCheckView(page: page, check: failed[index], job: job)
                } else {
                    CheckRow(page: page, check: failed[index])
                }
            }
            if !failed.isEmpty { afterFailed }
            ForEach(others.indices, id: \.self) { CheckRow(page: page, check: others[$0]) }
            ForEach(HeadCheck.Folded.allCases, id: \.self) { kind in
                let folded = sorted.filter { $0.folded == kind }
                if !folded.isEmpty {
                    PageRow(
                        name: CheckText.folded(folded), isOpen: open.contains(kind)
                    ) {
                        open.formSymmetricDifference([kind])
                    } icon: {
                        StateIcon(state: kind == .passed ? .passed : .skipped)
                    }
                    if open.contains(kind) { FoldedChecks(page: page, checks: folded) }
                }
            }
            if checks.cut {
                Text("There are more on GitHub").foregroundStyle(SoftLook.second.color)
                    .padding(.top, 12)
            }
        }
        .padding(.top, 10)
    }

    // What the agent has for the failed ones is right under them.
    @ViewBuilder private var afterFailed: some View {
        if let fix = page.fixes.fix(for: CIHold.item) {
            FixLine(fix: fix, page: page).padding(12)
            HairLine()
        }
        if page.suggestion.commits != nil {
            CISuggestionLine(page: page).padding(12)
            HairLine()
        }
    }
}

// One without a log in Bifrost, so a click opens its page.
private struct CheckRow: View {
    let page: ReviewPage
    let check: HeadCheck
    @Environment(\.openURL) private var openURL

    var body: some View {
        PageRow(
            name: check.name, summary: CheckText.summary(check, nil), leadsOut: check.url != nil,
            press: check.url.map { url in { openURL(url) } }
        ) {
            StateIcon(state: CheckText.icon(check))
        }
        .checkName(check, CheckText.leads(check), page)
    }
}

// The ones that passed or were skipped, under their row.
private struct FoldedChecks: View {
    let page: ReviewPage
    let checks: [HeadCheck]
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(checks.indices, id: \.self) { index in
                if index > 0 { HairLine().opacity(0.6) }
                row(checks[index])
            }
        }
        .background(SoftLook.sideBar.color)
        HairLine()
    }

    private func row(_ check: HeadCheck) -> some View {
        let word = check.passedAs == nil ? nil : PRText.outcome(check)
        return Group {
            if let url = check.url {
                Button { openURL(url) } label: { line(check, word) }
                    .buttonStyle(FoldedCheckStyle())
            } else {
                line(check, word).accessibilityElement(children: .ignore)
            }
        }
        .accessibilityLabel([check.name, word].compactMap(\.self).joined(separator: ", "))
        .checkName(check, CheckText.leads(check), page)
    }

    private func line(_ check: HeadCheck, _ word: String?) -> some View {
        HStack(spacing: PageRowLook.gap) {
            Text(check.name).lineLimit(1)
            if let word { Text(word).foregroundStyle(SoftLook.second.color).fixedSize() }
            Spacer(minLength: 0)
            if check.url != nil { PageRowArrow() }
        }
        .padding(.leading, PageRowLook.inside)
        .padding(.trailing, PageRowLook.side)
        .frame(minHeight: 34)
    }
}

private struct FoldedCheckStyle: ButtonStyle {
    @State private var isOver = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(isOver ? Look.hover.color : .clear)
            .contentShape(.rect)
            .onHover { isOver = $0 }
    }
}

extension View {
    // A long name is cut in the middle, as many of them only differ at the end. The tip has all of
    // it with what there's no room for, and the menu copies it.
    func checkName(_ check: HeadCheck, _ more: String?, _ page: ReviewPage) -> some View {
        truncationMode(.middle)
            .help([check.name, more].compactMap(\.self).joined(separator: "\n"))
            .contextMenu { Button("Copy name") { page.links.copy(check.name) } }
    }
}
