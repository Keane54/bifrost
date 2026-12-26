// The new commits since your review: the list in Overview, the arrows in the bar of Files, and one
// of them by itself (docs/behaviour/review-window.md, "One commit at a time"). Every rule is in
// CommitSteps.
import BifrostLook
import BifrostReviews
import BifrostWindows
import SwiftUI

// MARK: - The list in Overview

struct NewCommitsView: View {
    let commits: NewCommits
    let page: ReviewPage
    let go: (OverviewPoint.Goal) -> Void
    @State private var showsAll = false

    private var rows: [NewCommit] {
        Array(commits.list.prefix(showsAll ? .max : CommitSteps.mostListed))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            range.padding(.bottom, 4)
            ForEach(rows) { commit in
                HairLine()
                row(commit)
            }
            if rows.count < commits.list.count {
                HairLine()
                Button("Show all \(commits.list.count)") { showsAll = true }
                    .buttonStyle(QuietLink())
                    .padding(.top, 9)
            }
        }
        .task(id: rows.map(\.id)) { await page.steps.readSizes(rows) }
    }

    private var range: some View {
        HStack(spacing: 10) {
            if let range = CommitText.range(commits) { Text(range) }
            if let size = page.files.newSize {
                if commits.isReplaced { Text(CommitText.differ(size.files)) }
                SizeText(added: size.added, removed: size.removed)
            }
        }
        .font(OverviewLook.font(.second)).foregroundStyle(Look.second.color).lineLimit(1)
    }

    private func row(_ commit: NewCommit) -> some View {
        Button {
            go(.commit(commit.id))
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(verbatim: commit.title).font(OverviewLook.font(.name))
                        .tracking(Look.Role.name.tracking)
                        .foregroundStyle(Look.text.color).truncationMode(.tail)
                    Spacer(minLength: 0)
                    if let size = page.steps.sizes[commit.id] {
                        SizeText(added: size.added, removed: size.removed)
                            .font(OverviewLook.font(.second)).fixedSize()
                    }
                }
                Text(verbatim: CommitText.about(commit, now: page.now, zone: page.zone))
                    .font(OverviewLook.font(.second)).foregroundStyle(Look.second.color)
            }
            .lineLimit(1)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
        }
        .buttonStyle(QuietLink(isPlain: true))
        .help(commit.title)
    }
}

// MARK: - In Files

// One commit back or forward. They're at the same place in both bars, counted from the right, so
// the next click is where the last one was. One that leads nowhere isn't drawn, and its place
// stays.
struct CommitArrows: View {
    let page: ReviewPage

    var body: some View {
        HStack(spacing: 2) {
            arrow(.previousCommit, "chevron.left", -1)
            arrow(.nextCommit, "chevron.right", 1)
        }
    }

    private func arrow(_ command: ReviewCommand, _ symbol: String, _ step: Int) -> some View {
        let next = page.steps.neighbour(step)
        return BarButton(command.title, symbol, key: command.keyText) {
            if let next { page.show(commit: next) }
        }
        .keepsPlace(isShown: next != nil)
    }
}

// One commit in the place of Files.
struct CommitView: View {
    let page: ReviewPage
    private var steps: CommitSteps { page.steps }

    var body: some View {
        if let commit = steps.open {
            VStack(spacing: 0) {
                bar(commit)
                about(commit)
                code
            }
            .background(Look.page.color)
        }
    }

    private func bar(_ commit: NewCommit) -> some View {
        HStack(spacing: 8) {
            if let at = steps.at {
                Text("\(at + 1) of \(steps.list.count)").monospacedDigit()
                    .foregroundStyle(Look.second.color).fixedSize()
            }
            Text(verbatim: commit.title).font(WritingLook.text(.name, .semibold))
                .truncationMode(.tail).help(commit.title)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Button("All") { steps.close() }.help("Back to all the changes (Esc)")
                .accessibilityLabel("Back to all the changes")
            CommitArrows(page: page)
            LayoutPicker(files: page.files)
            OnlyCodeButton(page: page)
        }
        .lineLimit(1)
        .writingLook()
        .padding(.horizontal, 12)
        .frame(height: 40)
        .overlay(alignment: .bottom) { HairLine() }
    }

    // Whose it is, or what you asked for that only the whole comparison has.
    private func about(_ commit: NewCommit) -> some View {
        HStack(spacing: 8) {
            if steps.isRefused {
                Text(CommitText.refused)
                let path = steps.code.current.flatMap { page.files.row($0)?.path }
                Button(path == nil ? "Back to All" : "Show this file in All") {
                    steps.close()
                    if let path { page.files.go(to: path) }
                }
            } else {
                Text(verbatim: CommitText.about(commit, now: page.now, zone: page.zone))
                    .foregroundStyle(Look.second.color)
            }
            Spacer(minLength: 0)
        }
        .font(WritingLook.text(.note))
        .writingLook()
        .padding(.horizontal, WritingLook.side)
        .padding(.vertical, 8)
        .background(Look.sideBar.color)
        .overlay(alignment: .bottom) { HairLine() }
    }

    @ViewBuilder private var code: some View {
        if let problem = steps.problem {
            VStack(spacing: 8) {
                Text("Couldn\u{2019}t load commit").font(WritingLook.text(.heading))
                if let problem {
                    Text(problem).font(WritingLook.text(.prose))
                        .foregroundStyle(Look.second.color)
                        .multilineTextAlignment(.center).frame(maxWidth: 420)
                }
                Button("Try again") { steps.load() }
            }
            .writingLook()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !steps.isShown {
            DiffNote(text: "Loading commit\u{2026}")
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else if steps.code.shown.isEmpty {
            DiffNote(text: "This commit changes no files.")
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else {
            CommitCodeView(code: steps.code, page: page)
        }
    }
}
