// The new commits since your review: what's in their row in Overview, and one of them by itself,
// with the arrows to the others (docs/behaviour/review-window.md, "The rows" and "One commit at a
// time"). Every rule is in CommitSteps.
import BifrostLook
import BifrostReviews
import BifrostWindows
import SwiftUI

// MARK: - The row in Overview

// The new commits in their open row, the oldest first. One of them opens again, and has its files.
struct NewCommitsView: View {
    let commits: NewCommits
    let page: ReviewPage
    @State private var showsAll = false

    private var rows: [NewCommit] {
        Array(commits.list.prefix(showsAll ? .max : CommitSteps.mostListed))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if commits.isReplaced {
                RowLine(isFirst: true) {
                    Text(CommitText.replaced).font(OverviewLook.font(.note))
                        .foregroundStyle(SoftLook.second.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(rows) { commit in
                CommitLine(
                    commit: commit, isFirst: !commits.isReplaced && commit.id == rows.first?.id,
                    page: page)
            }
            RowLine(isFirst: rows.isEmpty && !commits.isReplaced) {
                if rows.count < commits.list.count {
                    Button("Show all \(commits.list.count)") { showsAll = true }
                        .buttonStyle(QuietLink(isUnderlined: true))
                } else if commits.isReplaced, let size = page.files.newSize {
                    Text(CommitText.differ(size.files)).foregroundStyle(SoftLook.second.color)
                }
                Spacer(minLength: 0)
                Button(CommitText.button(commits)) { page.go(.sinceReview) }
                    .buttonStyle(LookButtonStyle(style: QueueLook.style, small: true))
                    .help(CommitText.range(commits) ?? "")
            }
        }
        .task(id: rows.map(\.id)) { await page.steps.readSizes(rows) }
    }
}

private struct CommitLine: View {
    let commit: NewCommit
    let isFirst: Bool
    let page: ReviewPage

    private var fold: TalkFold { .commit(commit.id) }

    var body: some View {
        let isOpen = !page.talkFolds.isFolded(fold, usually: true)
        RowLine(isFirst: isFirst, press: { page.fold(fold) }) {
            PageRowChevron(isOpen: isOpen)
            Text(verbatim: commit.title).foregroundStyle(SoftLook.text.color)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: PageRowLook.gap) {
                if commit.isMerge {
                    Text("Merge")
                } else if let size = page.steps.sizes[commit.id] {
                    Text(size.files == 1 ? "1 file" : "\(size.files) files")
                }
                Text(commit.id.short)
            }
            .font(OverviewLook.font(.second)).foregroundStyle(SoftLook.second.color).fixedSize()
        }
        .lineLimit(1)
        .help("\(commit.title)\n\(CommitText.about(commit, now: page.now, zone: page.zone))")
        .accessibilityElement(children: .combine)
        .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
        if isOpen { CommitFiles(commit: commit, page: page) }
    }
}

// They're only read once you open it.
private struct CommitFiles: View {
    let commit: NewCommit
    let page: ReviewPage

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch page.steps.changed[commit.id] {
            case .loading, nil: note("Loading\u{2026}")
            case .failed(let why):
                HStack(spacing: 8) {
                    note("Couldn\u{2019}t load files").help(why ?? "")
                    Button("Try again") { page.steps.readFiles(of: commit) }
                        .buttonStyle(QuietLink(isUnderlined: true))
                }
            case .files(let files, let all):
                if files.isEmpty { note("No files") }
                ForEach(files) { file in
                    Button {
                        page.go(.commitFile(commit.id, file.path))
                    } label: {
                        HStack(spacing: PageRowLook.gap) {
                            Text(verbatim: file.path).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 0)
                            SizeText(added: file.added, removed: file.removed).fixedSize()
                        }
                        .frame(height: 24)
                        .contentShape(.rect)
                    }
                    .buttonStyle(QuietLink(isPlain: true))
                    .help(file.path)
                }
                if files.count < all {
                    Button("View all \(all)") { page.go(.commit(commit.id)) }
                        .buttonStyle(QuietLink(isUnderlined: true)).frame(height: 24)
                }
            }
        }
        // Under the title of the commit.
        .padding(.leading, PageRowLook.inside + 12 + PageRowLook.gap)
        .padding(.trailing, PageRowLook.side)
        .padding(.bottom, 8)
        .task(id: commit.id) { page.steps.readFiles(of: commit) }
    }

    private func note(_ text: String) -> some View {
        Text(text).foregroundStyle(SoftLook.second.color).frame(height: 24)
    }
}

// MARK: - In Files

// One commit back or forward. One that leads nowhere isn't drawn, and its place stays, so the next
// click is where the last one was.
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
            .background(SoftLook.page.color)
        }
    }

    private func bar(_ commit: NewCommit) -> some View {
        HStack(spacing: 8) {
            if let at = steps.at {
                Text("\(at + 1) of \(steps.list.count)").monospacedDigit()
                    .foregroundStyle(SoftLook.second.color).fixedSize()
            }
            Text(verbatim: commit.title).font(WritingLook.text(.name, .semibold))
                .truncationMode(.tail).help(commit.title)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            Button("All") { steps.close() }.help("Back to all the changes (Esc)")
                .accessibilityLabel("Back to all the changes")
            CommitArrows(page: page)
            ViewMenu(page: page)
            PanelButton(page: page)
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
                    .foregroundStyle(SoftLook.second.color)
            }
            Spacer(minLength: 0)
        }
        .font(WritingLook.text(.note))
        .writingLook()
        .padding(.horizontal, WritingLook.side)
        .padding(.vertical, 8)
        .background(SoftLook.sideBar.color)
        .overlay(alignment: .bottom) { HairLine() }
    }

    @ViewBuilder private var code: some View {
        if let problem = steps.problem {
            VStack(spacing: 8) {
                Text("Couldn\u{2019}t load commit").font(WritingLook.text(.heading))
                if let problem {
                    Text(problem).font(WritingLook.text(.prose))
                        .foregroundStyle(SoftLook.second.color)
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
