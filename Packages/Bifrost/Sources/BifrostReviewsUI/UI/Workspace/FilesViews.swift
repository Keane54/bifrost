// Files, all but the list beside it and the drawing of the code: the bar, find in its place, the
// line that says why you see what you see, and the header of each file
// (docs/behaviour/review-window.md, "Files").
import AppKit
import BifrostFoundation
import BifrostLook
import BifrostReviews
import SwiftUI

struct FilesView: View {
    let page: ReviewPage
    private var files: FilesPage { page.files }

    var body: some View {
        switch files.changes {
        case .none: EmptyPage()
        case .loading:
            if let line = files.copy.line {
                VStack(spacing: 8) {
                    Text(line).foregroundStyle(Look.second.color).monospacedDigit()
                    Button("Cancel") { files.cancelCopy() }
                }
                .writingLook()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                DiffNote(text: "Loading changes\u{2026}")
            }
        case .failed:
            VStack(spacing: 8) {
                Text("Couldn\u{2019}t load changes").font(WritingLook.text(.heading))
                if let problem = files.problem {
                    Text(problem).font(WritingLook.text(.prose))
                        .foregroundStyle(Look.second.color)
                        .multilineTextAlignment(.center).frame(maxWidth: 420)
                }
                Button("Try again") { files.load() }
            }
            .writingLook()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .shown:
            VStack(spacing: 0) {
                FilesBar(page: page)
                FilesNotice(files: files, writing: page.writing)
                if files.shown.isEmpty {
                    NoFiles(page: page)
                } else {
                    code
                }
            }
        }
    }

    private var code: some View {
        DiffViewer(
            DiffShown(
                layout: files.choices.layout, comparison: files.comparisonID, files: files.shown,
                cards: page.writing.cards + page.findings.cards + page.notes.cards
                    + page.explainCards,
                matches: files.finder.find?.matches ?? [],
                match: files.finder.match,
                header: { AnyView(FileHeader(path: $0, files: files)) },
                card: { AnyView(WritingCard(id: $0, page: page)) },
                picked: page.writing.picked + (page.explainedPlace.map { [$0] } ?? []),
                agents: page.findings.lines,
                actions: page.codeActions,
                foot: AnyView(FilesFoot(page: page))),
            jump: files.jump, tell: { files.heard($0) }
        )
        .environment(\.codeSize, page.codeSize)
    }
}

// MARK: - The bar

struct FilesBar: View {
    let page: ReviewPage
    private var files: FilesPage { page.files }
    @State private var width = 0.0

    var body: some View {
        HStack(spacing: 8) {
            if files.finder.find != nil {
                FindBar(page: page)
            } else {
                BarButton(
                    "File list", "list.bullet", key: "F", isOn: page.showsFileList,
                    run: page.toggleFiles)
                // With no room for all of it, what's left to view is said in fewer words first.
                scope.layoutPriority(2)
                if width > 700, let commits = files.commits {
                    Text(commits).foregroundStyle(Look.second.color)
                        .help("The versions that are compared").layoutPriority(2)
                }
                left.padding(.leading, 4).layoutPriority(1)
                open
                if files.hidesSome {
                    Button("\(FilesText.hidden(files.rows)) \u{00b7} Show all") { files.showAll() }
                        .buttonStyle(WordButtonStyle()).layoutPriority(2)
                }
                Spacer(minLength: 0)
                if files.isLoading { ProgressView().controlSize(.small) }
                options
                BarButton("Find in changes", "magnifyingglass", key: "\u{2318}F") {
                    files.finder.open()
                }
                if !page.steps.list.isEmpty { CommitArrows(page: page) }
                LayoutPicker(files: files)
                OnlyCodeButton(page: page)
            }
        }
        .lineLimit(1)
        .writingLook()
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(Look.page.color)
        .overlay(alignment: .bottom) { HairLine() }
        .onGeometryChange(for: Double.self) {
            $0.size.width
        } action: {
            width = $0
        }
    }

    // What's left to view is right beside the name of its comparison.
    @ViewBuilder private var left: some View {
        if let left = files.leftNow {
            HStack(spacing: 7) {
                ViewedRing(share: files.shareViewed)
                ViewThatFits(in: .horizontal) {
                    Text(left.text)
                    Text(left.brief)
                }
                .monospacedDigit()
            }
            .foregroundStyle(Look.second.color)
            .help(files.leftTip)
            .accessibilityElement(children: .combine)
        }
    }

    // How many conversations and findings are still open. A click is M.
    @ViewBuilder private var open: some View {
        let count = page.walk.stops.count
        if count > 0 {
            Button {
                page.goToStop(1)
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "bubble.left").font(.system(size: 12))
                    Text("\(count)").monospacedDigit()
                }
                .padding(.horizontal, 5)
                .frame(height: 24)
            }
            .buttonStyle(WordButtonStyle())
            .fixedSize()
            .help("Next conversation or finding  M")
            .accessibilityLabel("Next conversation or finding")
            .accessibilityValue("\(count) open")
        }
    }

    @ViewBuilder private var scope: some View {
        let name = FilesText.scope(files.comparison, isSince: files.isSince)
        if files.canChoose {
            Menu {
                choice(.sinceReview, FilesText.sinceReview)
                    .disabled(!files.canCompareWithReview)
                choice(.all, FilesText.allChanges)
            } label: {
                HStack(spacing: 6) {
                    Text(name).font(WritingLook.text(.name, .semibold))
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 9))
                        .foregroundStyle(Look.faint.color)
                }
                .padding(.horizontal, 8)
                .frame(height: 26)
            }
            .menuStyle(.button)
            .buttonStyle(WordButtonStyle(colour: Look.text))
            .menuIndicator(.hidden)
            .fixedSize()
            .help(files.whyAll ?? "")
        } else {
            Text(name).font(WritingLook.text(.name, .semibold)).padding(.horizontal, 8)
        }
    }

    // Each says what's left in it.
    private func choice(_ scope: ReviewScope, _ name: String) -> some View {
        let left = files.leftLines.first { $0.scope == scope }
        return Toggle(
            isOn: Binding(
                get: { files.isSince == (scope == .sinceReview) }, set: { _ in files.load(scope) })
        ) {
            Text(name)
            if let left { Text(left.text) }
        }
    }

    private var options: some View {
        @Bindable var files = files
        let open = files.rows.rows.count { $0.counts && $0.viewed != .yes }
        return Menu {
            Toggle("Hide viewed files", isOn: $files.hidesViewed)
            Picker("Order", selection: $files.choices.byPath) {
                Text("Reading order").tag(false)
                Text("By path").tag(true)
            }
            if !files.filter.isEmpty, open > 0 {
                Divider()
                Button(open == 1 ? "Mark 1 file as viewed" : "Mark \(open) files as viewed") {
                    files.markViewed(files.rows.rows.map(\.path))
                }
            }
        } label: {
            Image(systemName: "slider.horizontal.3")
        }
        .menuStyle(.button)
        .buttonStyle(BarButtonStyle())
        .menuIndicator(.hidden)
        .fixedSize()
        .help("View options")
        .accessibilityLabel("View options")
    }
}

struct OnlyCodeButton: View {
    let page: ReviewPage

    var body: some View {
        BarButton(
            "Only the code",
            page.showsOnlyCode
                ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
            key: ".", isOn: page.showsOnlyCode, run: page.toggleOnlyCode)
    }
}

// One column or side by side.
struct LayoutPicker: View {
    let files: FilesPage

    var body: some View {
        HStack(spacing: 0) {
            part("One column", "text.rectangle", isSide: false)
            Look.hairline.color.frame(width: 1)
            part("Side by side", "rectangle.split.2x1", isSide: true)
        }
        .frame(height: 22)
        .padding(1)
        .overlay { Rectangle().strokeBorder(Look.controlEdge.color).allowsHitTesting(false) }
        .fixedSize()
    }

    private func part(_ title: String, _ symbol: String, isSide: Bool) -> some View {
        let isOn = files.choices.sideBySide == isSide
        return Button {
            files.choices.sideBySide = isSide
        } label: {
            Image(systemName: symbol).font(.system(size: 12))
        }
        .buttonStyle(TabStyle(isOn: isOn))
        .help("\(title)  U")
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

// Find takes the bar's place, so the code stays where it is.
private struct FindBar: View {
    let page: ReviewPage
    private var files: FilesPage { page.files }

    var body: some View {
        let has = files.finder.find?.matches.isEmpty == false
        HStack(spacing: 8) {
            FindField(
                text: files.finder.find?.text ?? "", asked: files.finder.asked,
                search: { files.finder.search($0) }, next: { files.finder.nextMatch(1) },
                close: close
            )
            .padding(.horizontal, 9)
            .frame(maxWidth: 320, minHeight: 28, maxHeight: 28)
            .background(Look.field.color)
            .border(Look.accent.color)
            Text(files.finder.find.map(FilesText.matches) ?? "").monospacedDigit()
                .foregroundStyle(Look.second.color)
            if let part = files.finder.find.flatMap(FilesText.part) {
                Text(part).foregroundStyle(Look.second.color)
            }
            Group {
                BarButton("Previous match", "chevron.up") { files.finder.nextMatch(-1) }
                BarButton("Next match", "chevron.down") { files.finder.nextMatch(1) }
            }
            .disabled(!has)
            Spacer(minLength: 0)
            Button("Done", action: close)
        }
    }

    private func close() {
        files.finder.close()
        page.focusCode()
    }
}

// The Mac's own text field. It takes the focus at once, before the next key: until it has it, a
// letter would still be a key of the window. Return goes on to the next match and stays here.
private struct FindField: NSViewRepresentable {
    let text: String
    // A new number asks for the focus again.
    let asked: Int
    let search: (String) -> Void
    let next: () -> Void
    let close: () -> Void

    func makeCoordinator() -> Keeper { Keeper(self) }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = Fonts.look(.name)
        field.textColor = Look.text.nsColor
        field.placeholderAttributedString = NSAttributedString(
            string: "Find in changes",
            attributes: [.foregroundColor: Look.faint.nsColor, .font: Fonts.look(.name)])
        field.setAccessibilityLabel("Find in changes")
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.shown = self
        if field.stringValue != text { field.stringValue = text }
        if context.coordinator.asked != asked {
            context.coordinator.asked = asked
            field.window?.makeFirstResponder(field)
        }
    }

    final class Field: NSTextField {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.makeFirstResponder(self)
        }
    }

    @MainActor
    final class Keeper: NSObject, NSTextFieldDelegate {
        var shown: FindField
        var asked: Int

        init(_ shown: FindField) {
            self.shown = shown
            asked = shown.asked
        }

        func controlTextDidChange(_ note: Notification) {
            if let field = note.object as? NSTextField { shown.search(field.stringValue) }
        }

        func control(
            _ control: NSControl, textView: NSTextView, doCommandBy selector: Selector
        ) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)): shown.next()
            case #selector(NSResponder.cancelOperation(_:)): shown.close()
            default: return false
            }
            return true
        }
    }
}

// MARK: - What the comparison says

// One line, and only when what you see isn't what you'd expect.
private struct FilesNotice: View {
    let files: FilesPage
    let writing: ReviewWriting

    // One at a time, and what could cost you your words comes first. Only a push is said as well
    // when something else couldn't be loaded.
    var body: some View {
        let unplaced = writing.unplaced.count
        if writing.trouble == .unsaved {
            line(DraftTrouble.unsaved.message)
        } else if files.couldntChange {
            line("Couldn\u{2019}t load changes", "Try again", why: files.problem) { files.load() }
            if !files.wantsLatest, let news = files.news { line(news) }
        } else if let news = files.news {
            line(news)
        } else if let problem = writing.moveProblem {
            line(problem, "Try again") { writing.moveDraft() }
        } else if unplaced > 0 {
            let text = WritingText.unplaced(unplaced, tried: writing.hasMoved)
            line(text, writing.hasMoved ? nil : "Move draft") { writing.moveDraft() }
                .disabled(writing.isMoving)
        } else if let why = files.whyAll, !files.isSince {
            line(why)
        } else if !files.shown.isEmpty, files.isSince,
            let text = files.comparison.flatMap(FilesText.target)
        {
            line(text, FilesText.Page.Way.reviewChanges.title) {
                files.load(.all, toFirstNotViewed: true)
            }
        } else if let trouble = writing.trouble {
            line(trouble.message)
        }
    }

    private func line(_ news: FilesText.News) -> some View {
        line(news.text, news.button) {
            if news.commit == nil {
                files.load(.all, latest: true, toFirstNotViewed: true)
            } else {
                files.load(latest: true)
            }
        }
        .disabled(files.isLoading)
    }

    private func line(
        _ text: String, _ button: String? = nil, why: String? = nil,
        _ press: @escaping () -> Void = {}
    ) -> some View {
        HStack(spacing: 8) {
            Text(text).font(WritingLook.text(.note)).layoutPriority(1)
            if let why {
                Text(why).font(WritingLook.text(.note)).foregroundStyle(Look.second.color)
                    .lineLimit(1).help(why)
            }
            if let button { Button(button, action: press) }
            Spacer(minLength: 0)
        }
        .writingLook()
        .padding(.horizontal, WritingLook.side)
        .padding(.vertical, 8)
        .background(Look.sideBar.color)
        .overlay(alignment: .bottom) { HairLine() }
    }
}

private struct NoFiles: View {
    let page: ReviewPage
    private var files: FilesPage { page.files }

    // It counts as seen only while the files can be seen.
    private struct Seen: Equatable {
        var comparison: UUID
        var isShown: Bool
    }

    var body: some View {
        if let comparison = files.comparison {
            let says = FilesText.empty(comparison, files.rows, filter: files.filter)
            VStack(spacing: 8) {
                Text(says.title).font(WritingLook.text(.heading))
                if let detail = says.detail {
                    Text(detail).font(WritingLook.text(.prose))
                        .foregroundStyle(Look.second.color)
                }
                if let way = says.way { Button(way.title) { go(way) }.padding(.top, 4) }
            }
            .writingLook()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: Seen(comparison: files.comparisonID, isShown: page.showsFiles)) {
                // There's no code that could say so. A filter that hides it all doesn't count.
                if page.showsFiles, files.filter.isEmpty {
                    files.heard(.drawn(comparison: files.comparisonID))
                }
            }
        }
    }

    private func go(_ way: FilesText.Page.Way) {
        switch way {
        case .allChanges: files.load(.all)
        case .reviewChanges: files.load(.all, toFirstNotViewed: true)
        case .showAll: files.showAll()
        }
    }
}

// Under the last file: what's left, and the way on.
private struct FilesFoot: View {
    let page: ReviewPage
    private var files: FilesPage { page.files }

    var body: some View {
        if let left = files.leftNow {
            HStack(spacing: WritingLook.side) {
                if left.isDone { ViewedIcon(state: .viewed, size: 18) }
                Text(left.full).help(files.leftTip)
                if !left.isDone {
                    Button("Next file") { files.goToNext() }.help("Next file to view")
                        .keepsPlace(isShown: files.hasNext)
                } else {
                    Button("Submit review\u{2026}") { page.submitReview() }
                        .disabled(!page.canSubmit)
                        .help(page.submitHold ?? "")
                }
            }
            .writingLook()
            .foregroundStyle(Look.second.color)
            .lineLimit(1)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

// MARK: - A file's header

// The left of a file's own line above its code: it folds the file, and says which one it is. The
// folder is cut off before the name.
struct FileTitle: View {
    let path: String
    let isFolded: Bool
    var isOff = false
    let fold: () -> Void

    var body: some View {
        let path = withoutHiddenCharacters(path)
        let name = FileName(path)
        Button(action: fold) {
            Chevron(isOpen: !isFolded).frame(width: 18, height: 22)
        }
        .buttonStyle(WordButtonStyle())
        .disabled(isOff)
        .accessibilityLabel(isFolded ? "Expand \(path)" : "Collapse \(path)")
        HStack(spacing: 0) {
            if !name.folder.isEmpty {
                Text(name.folder + "/").truncationMode(.head)
                    .foregroundStyle(Look.second.color)
            }
            Text(name.name).font(WritingLook.text(.name, .semibold)).truncationMode(.middle)
                .layoutPriority(1)
        }
        .layoutPriority(1)
        .help(path)
    }
}

extension View {
    // The band of a file's header, from edge to edge.
    func fileHeader() -> some View {
        lineLimit(1)
            .writingLook()
            .padding(.leading, 12)
            .padding(.trailing, WritingLook.end)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Look.band.color)
            .overlay(alignment: .bottom) { HairLine() }
    }
}

struct FileHeader: View {
    let path: String
    let files: FilesPage
    // Below this the state is short, and what you can also get from the list isn't there.
    private static let narrow = 560.0

    var body: some View {
        GeometryReader { place in
            line(isNarrow: place.size.width <= Self.narrow).fileHeader()
        }
    }

    private func line(isNarrow: Bool) -> some View {
        let isFolded = files.file(path)?.folded ?? false
        // While it's tried again, it's open and says that it loads.
        let isUnloaded = isFolded && files.unloaded.contains(path)
        let row = files.row(path)
        return HStack(spacing: 9) {
            FileTitle(path: path, isFolded: isFolded, isOff: isUnloaded) { files.fold(path) }
            if let row {
                SizeText(added: row.added, removed: row.removed).fixedSize()
                about(row).font(WritingLook.text(.second)).foregroundStyle(Look.second.color)
            }
            Spacer(minLength: 0)
            if isUnloaded {
                Text("Couldn\u{2019}t load changes")
                Button("Try again") { files.loadAgain(path) }
            }
            if let row, row.counts {
                if !isNarrow, files.hasUpdate(row) { update }
                StateButton(
                    state: FilesText.ViewedState(row.viewed), isShort: isNarrow, why: why(row),
                    isOff: row.viewed != .yes && !files.canMark(path)
                ) { files.toggleViewed(path) }
            }
        }
    }

    // Only what changed since you viewed it, or all of it again.
    private var update: some View {
        let isOnly = files.sinceViewed.contains(path)
        return Button(isOnly ? "View all" : "View update") {
            files.showSinceViewed(path, !isOnly)
        }
        .buttonStyle(QuietLink(isUnderlined: true))
        .fixedSize()
        .help(isOnly ? "Show the whole diff again" : "Show only what changed since you viewed it")
    }

    private var branch: String { files.comparison?.bases.base.branch ?? "" }

    private func why(_ row: FileList.Row) -> String? {
        if case .not(let why) = row.viewed { FilesText.why(why, branch: branch) } else { nil }
    }

    @ViewBuilder
    private func about(_ row: FileList.Row) -> some View {
        if let from = row.file.shownOldPath.map(withoutHiddenCharacters) {
            Text("Moved from \(from)").truncationMode(.head).help(from)
        }
        if let mode = row.file.shownMode { Text(FilesText.mode(mode)) }
        if !row.counts {
            Text("No longer changed in this pull request")
        } else if let reason = row.file.generated {
            Text("Generated \u{00b7} \(reason)")
        }
        let isWhole = files.withoutUpdate.contains(path)
        if let text = isWhole
            ? FilesText.noUpdate : FilesText.fullDiff(row.file.state, branch: branch)
        {
            Text("Full diff").help(text)
        }
    }
}

// The one state a file is in. A click marks it, or takes the mark away.
private struct StateButton: View {
    let state: FilesText.ViewedState
    let isShort: Bool
    let why: String?
    let isOff: Bool
    let press: () -> Void

    var body: some View {
        Button(action: press) {
            HStack(spacing: 6) {
                ViewedIcon(state: state, size: 15)
                Text(isShort ? state.short : state.word)
            }
            .padding(.leading, 8)
            .frame(height: 26)
        }
        .buttonStyle(WordButtonStyle(colour: state == .updated ? Look.accent : Look.second))
        .fixedSize()
        .disabled(isOff)
        .help([why, "\(state.act) (\u{21e7}V)"].compactMap(\.self).joined(separator: "\n"))
        .accessibilityLabel(state.word)
        .accessibilityHint(state.act)
    }
}
