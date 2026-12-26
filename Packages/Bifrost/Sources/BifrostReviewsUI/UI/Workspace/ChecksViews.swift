// Checks of the review window: what failed first, then what still runs, and what passed folded
// away (docs/behaviour/review-window.md, "Checks").
import AppKit
import BifrostLook
import BifrostReviews
import SwiftUI

struct ChecksView: View {
    let page: ReviewPage
    // The ones that passed are only a number until you want them.
    @State private var showsPassed = false

    var body: some View {
        if page.pr == nil {
            EmptyPage()
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) { content }
                    .font(OverviewLook.font(.name))
                    .tracking(Look.Role.name.tracking)
                    .foregroundStyle(Look.text.color)
                    .padding(EdgeInsets(top: 26, leading: 32, bottom: 60, trailing: 32))
                    .frame(maxWidth: 860, alignment: .leading)
                    .frame(maxWidth: .infinity)
            }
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
                if !page.logs.jobs.isEmpty { page.files.loadSoon() }
            }
            .onChange(of: page.files.changes) { page.logs.place() }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch page.facts.head {
        case nil: Text("Loading checks\u{2026}").foregroundStyle(Look.second.color)
        case .unread(let why):
            ReadProblem(page: page, text: "Couldn\u{2019}t load checks", detail: why)
        case .whole(let head, let at), .part(let head, let at):
            let checks = head.read.checks
            if page.facts.isHeadOld {
                ReadProblem(page: page, text: "Couldn\u{2019}t refresh", from: at)
                    .padding(.bottom, 14)
            }
            let listed = page.listedChecks
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(listed?.text ?? PRText.checks(checks)).font(OverviewLook.font(.title))
                    .tracking(Look.Role.title.tracking)
                    .foregroundStyle(Look.strong.color)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                RerunButton(page: page)
                AgentFixButton(page: page)
            }
            Text("On commit \(head.read.head.short)").foregroundStyle(Look.second.color)
                .padding(.top, 4)
                .textSelection(.enabled)
            RerunLines(page: page)
            AgentFixLine(page: page)
            if let listed {
                if let from = listed.detail { Text(from).foregroundStyle(Look.second.color) }
                ReadProblem(page: page, text: "Couldn\u{2019}t load checks").padding(.top, 14)
            }
            // The ones of another commit would say something about this one.
            if checks.onHead { list(checks) }
        }
    }

    @ViewBuilder
    private func list(_ checks: HeadChecks) -> some View {
        let sorted = PRText.sorted(checks.checks)
        let passed = sorted.filter { $0.outcome == .passed && $0.passedAs == nil }
        let skipped = sorted.filter { $0.outcome == .passed && $0.passedAs != nil }
        let failed = sorted.filter(\.isFailed)
        let others = sorted.filter { $0.outcome != .passed && !$0.isFailed }
        if !failed.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(failed.indices, id: \.self) { index in
                    HairLine()
                    if let job = failed[index].job {
                        FailedCheckView(page: page, check: failed[index], job: job)
                    } else {
                        CheckLine(check: failed[index], isStrong: true)
                    }
                }
                HairLine()
            }
            .padding(.top, 22)
            if let fix = page.fixes.fix(for: CIHold.item) {
                FixLine(fix: fix, page: page).padding(.top, 12)
            }
            CISuggestionLine(page: page).padding(.top, 12)
        }
        VStack(alignment: .leading, spacing: 0) {
            ForEach(others.indices, id: \.self) { CheckLine(check: others[$0]) }
            if !passed.isEmpty {
                Button {
                    showsPassed.toggle()
                } label: {
                    HStack(spacing: 10) {
                        StateIcon(state: .passed)
                        Text(passed.count == 1 ? "1 check passed" : "\(passed.count) checks passed")
                            .font(OverviewLook.font(.name, .semibold))
                        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Look.second.color)
                            .rotationEffect(.degrees(showsPassed ? 90 : 0))
                    }
                    .frame(height: 32)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityValue(showsPassed ? "Shown" : "Hidden")
                if showsPassed {
                    ForEach(passed.indices, id: \.self) {
                        CheckLine(check: passed[$0], isListed: true)
                    }
                }
            }
            ForEach(skipped.indices, id: \.self) { CheckLine(check: skipped[$0]) }
            if checks.cut {
                Text("There are more on GitHub").foregroundStyle(Look.second.color)
                    .padding(.top, 8)
            }
        }
        .padding(.top, 22)
    }
}

private struct CheckLine: View {
    let check: HeadCheck
    var isStrong = false
    // Under its heading, which has the mark.
    var isListed = false

    var body: some View {
        HStack(spacing: 10) {
            if isListed { Color.clear.frame(width: 14, height: 1) } else { icon }
            Text(check.name).font(OverviewLook.font(.name, isStrong ? .semibold : nil))
                .lineLimit(1).truncationMode(.middle)
                .textSelection(.enabled)
                .help(check.name)
            // The heading says that these passed.
            if !isListed {
                Text(PRText.outcome(check) + (isOptional ? ", optional" : ""))
                    .foregroundStyle(Look.second.color).fixedSize()
            }
            Spacer(minLength: 0)
            if let url = check.url {
                Link(destination: url) { Text("View") }
                    .buttonStyle(LookButtonStyle(style: QueueLook.style, small: true))
                    .accessibilityLabel("View \(check.name)")
            }
        }
        .frame(height: isStrong ? 40 : 30)
    }

    // It's in nobody's way, although it failed.
    private var isOptional: Bool { check.isFailed && check.need == .notRequired }

    @ViewBuilder private var icon: some View {
        switch check.outcome {
        case .failed: StateIcon(state: isOptional ? .warning : .failed)
        case .running: StateIcon(state: .running)
        case .other: StateIcon(state: .unknown)
        case .passed: StateIcon(state: .skipped)
        }
    }
}
