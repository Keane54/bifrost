// The bar at the top of the review window: what you can do with the list over the queue, and the
// open pull request with its four views and its main button over the rest (docs/behaviour/
// review-window.md, "The bar and the panels"). The window's three buttons are the Mac's own, at the
// place it gives them, which is why the bar is as high as an empty compact toolbar.
import AppKit
import BifrostFoundation
import BifrostLook
import BifrostReviews
import BifrostWindows
import SwiftUI

enum BarLook {
    static let height: CGFloat = 40
    // The line under it.
    static let notice: CGFloat = 34
    // What the window's own three buttons take.
    static let lights: CGFloat = 80
    static let side: CGFloat = 20
    static let end: CGFloat = 12
    static let gap: CGFloat = 10
    // The button that brings the list back, and More.
    static let icon: CGFloat = 24
    static let afterList: CGFloat = 14
    // Between two of the four views, and what's more than that between them and the number. They
    // come closer in a narrow window, down to where they'd rather lose their numbers.
    static let tabGap: CGFloat = 14
    static let closeGap: CGFloat = 6
    static let leastGap: CGFloat = 4
    static let numberGap: CGFloat = 4
    // What's before the number or the mark of a view, and that with a number of two digits.
    static let markGap: CGFloat = 6
    static let mark: CGFloat = 20
    // There's always room for those and for a main button, so nothing beside them moves when they
    // turn up.
    static let button: CGFloat = 130
}

// What the bars know about the window.
@MainActor
@Observable
final class ReviewBarState {
    var isListHidden = false
    // The window's buttons are away then.
    var isFullScreen = false
    @ObservationIgnored var run: (ReviewCommand) -> Void = { _ in }
    // Starts a note about the whole pull request, where you can see it.
    @ObservationIgnored var addNote: () -> Void = {}
    // A double-click on the bar.
    @ObservationIgnored var doubleClicked: () -> Void = {}

    var leading: CGFloat { isFullScreen ? 14 : BarLook.lights }
}

// SwiftUI in the strip of the title. The strip isn't a safe area to keep out of, and a drag on a
// button isn't one of the window.
final class BarHost: NSHostingView<AnyView> {
    required init(rootView: AnyView) {
        super.init(rootView: rootView)
        safeAreaRegions = []
        sizingOptions = []
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var mouseDownCanMoveWindow: Bool { false }
}

struct BarSurface: ViewModifier {
    let state: ReviewBarState

    func body(content: Content) -> some View {
        content
            .tracking(QueueLook.tracking)
            .frame(maxWidth: .infinity)
            .frame(height: BarLook.height)
            .background {
                SoftLook.raised.color
                    .gesture(WindowDragGesture())
                    .simultaneousGesture(
                        TapGesture(count: 2).onEnded { state.doubleClicked() })
            }
            .overlay(alignment: .bottom) { HairLine() }
    }
}

struct BarButton: View {
    let title: String
    let symbol: String
    let isOn: Bool
    let tip: String
    let run: () -> Void

    init(
        _ title: String, _ symbol: String, key: String? = nil, isOn: Bool = false,
        tip: String? = nil, run: @escaping () -> Void
    ) {
        self.title = title
        self.symbol = symbol
        self.isOn = isOn
        self.tip = tip ?? [title, key].compactMap(\.self).joined(separator: "  ")
        self.run = run
    }

    var body: some View {
        Button(action: run) { Image(systemName: symbol) }
            .buttonStyle(BarButtonStyle(isOn: isOn))
            .help(tip)
            .accessibilityLabel(title)
            .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

extension View {
    // Out of the way without anything beside it moving. Nobody can click it or come to it then.
    func keepsPlace(isShown: Bool) -> some View {
        opacity(isShown ? 1 : 0).disabled(!isShown).accessibilityHidden(!isShown)
    }
}

struct BarButtonStyle: ButtonStyle {
    var isOn = false

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, isOn: isOn)
    }

    private struct Face: View {
        let configuration: Configuration
        let isOn: Bool
        @Environment(\.isEnabled) private var isEnabled
        @State private var isPointed = false

        var body: some View {
            let isLit = isEnabled && (isPointed || configuration.isPressed)
            configuration.label
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle((isOn || isLit ? SoftLook.strong : SoftLook.second).color)
                .frame(width: 24, height: 24)
                .background((isOn ? Look.selected : isLit ? Look.hover : nil)?.color ?? .clear)
                .opacity(isEnabled ? 1 : 0.4)
                .contentShape(.rect)
                .onHover { isPointed = $0 }
        }
    }
}

// MARK: - Over the pull request

struct ReviewBar: View {
    let page: ReviewPage
    let state: ReviewBarState
    let search: SearchBox
    @State private var width: CGFloat = 0

    var body: some View {
        Group {
            if page.showsTable { all } else { open }
        }
        .padding(.trailing, BarLook.end)
        // As wide as the window gives it. What doesn't fit yet would count as room otherwise.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .modifier(BarSurface(state: state))
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
    }

    private var all: some View {
        HStack(spacing: 8) {
            Text("Pull requests").font(QueueLook.font(.heading))
                .foregroundStyle(SoftLook.strong.color)
            Spacer(minLength: 0)
            SearchBoxView(box: search, text: page.search).frame(maxWidth: 280)
            LookAgainButton(page: page, state: state)
            MoreMenu(page: page, state: state)
        }
        .padding(.leading, state.leading + 12)
    }

    private var open: some View {
        let action = page.mainAction
        let list = state.isListHidden ? BarLook.icon + BarLook.afterList : 0
        let side = state.isListHidden ? state.leading : BarLook.side
        let room = BarRoom(page, action, width: width - side - list)
        return HStack(spacing: 0) {
            if state.isListHidden {
                ListButton(state: state).padding(.trailing, BarLook.afterList)
            }
            if let pr = page.pr {
                HStack(spacing: 7) {
                    if room.showsRepo {
                        Text(pr.repo.name).font(QueueLook.font(.name, .semibold))
                            .foregroundStyle(SoftLook.strong.color)
                    }
                    NumberLink(number: pr.number, canOpen: page.links.openOnGitHub != nil) {
                        state.run(.openOnGitHub)
                    }
                }
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                ReviewTabs(page: page, state: state, room: room)
                    .padding(.leading, BarLook.numberGap + room.gap / 2)
                Spacer(minLength: 0)
                if let action {
                    MainButton(action: action, page: page, words: room.words)
                }
                MoreMenu(page: page, state: state).padding(.leading, BarLook.gap)
            } else {
                Spacer(minLength: 0)
            }
        }
        .padding(.leading, side)
    }
}

// What there's room for. The name of the repository goes first, then the views come closer, and
// then they lose their numbers. The main button is only cut after that, which takes a long line
// about a submission or a very wide list, and its tip has all of it.
@MainActor
struct BarRoom {
    var showsRepo = true
    var gap = BarLook.tabGap
    // The views that have room beside their name. Overview has nothing to put there, and only has
    // it so that all of them are as far apart.
    var marked: [ReviewSection] = ReviewSection.allCases
    // How wide the text of the main button can be, when that's less than it is.
    var words: CGFloat?

    // width: from the name of the repository to the end of the bar.
    init(_ page: ReviewPage, _ action: MainAction?, width: CGFloat) {
        guard width > 0, let pr = page.pr else { return }
        // Three between the views, one before them and one after.
        let gaps: CGFloat = 5
        let button = action.map(MainButton.width) ?? 0
        var spare =
            width - TextWidth.of("#\(pr.number)") - BarLook.numberGap - ReviewTabs.width
            - BarLook.gap - BarLook.icon - BarLook.end - max(button, BarLook.button)
        // None of this looks at the numbers themselves, or the views would move with them.
        for some: [ReviewSection] in [
            ReviewSection.allCases, [.feedback, .files, .checks], [.checks],
        ] {
            marked = some
            if spare >= CGFloat(some.count) * BarLook.mark + gaps * BarLook.closeGap { break }
        }
        // There's nothing to spare for a longer button then.
        if marked == [.checks] { spare += max(button, BarLook.button) - button }
        spare -= CGFloat(marked.count) * BarLook.mark
        gap = min(max(spare / gaps, BarLook.leastGap), BarLook.tabGap)
        spare -= gaps * gap
        showsRepo = TextWidth.of(pr.repo.name, isMedium: true) + 7 <= spare
        if spare < 0, let action { words = max(MainButton.words(action) + spare, 0) }
    }

    // A longer number than there's room for goes on into the gap, as far as the next name allows.
    func shows(_ count: Int, in section: ReviewSection) -> Bool {
        marked.contains(section)
            && BarLook.markGap + TextWidth.of("\(count)") + BarLook.leastGap <= BarLook.mark + gap
    }
}

// Under the bar for as long as your draft isn't safe, whichever view you're in, as nobody would go
// and look for it.
struct DraftNotice: View {
    let page: ReviewPage

    var body: some View {
        if let trouble = page.writing.trouble, !page.showsTable {
            HStack(spacing: 8) {
                StateIcon(state: .failed)
                Text(trouble.message).lineLimit(1).help(trouble.message)
                Spacer(minLength: 0)
            }
            .font(QueueLook.font(.name))
            .tracking(QueueLook.tracking)
            .foregroundStyle(SoftLook.text.color)
            .padding(.horizontal, BarLook.side)
            .frame(height: BarLook.notice)
            .background(SoftLook.sideBar.color)
            .overlay(alignment: .bottom) { HairLine() }
            .accessibilityElement(children: .combine)
        }
    }
}

private struct NumberLink: View {
    let number: Int
    let canOpen: Bool
    let open: () -> Void
    @State private var isPointed = false

    var body: some View {
        let text = Text(verbatim: "#\(number)").font(QueueLook.font(.name))
            .foregroundStyle((isPointed ? SoftLook.strong : SoftLook.second).color)
        if canOpen {
            Button(action: open) {
                text.underline(isPointed)
                    .frame(maxHeight: .infinity)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .onHover { isPointed = $0 }
            .help("Open on GitHub")
            .accessibilityLabel("Open #\(number) on GitHub")
            .accessibilityAddTraits(.isLink)
        } else {
            text
        }
    }
}

// The four views, as words. All of them are always there, so nothing moves with what's read.
private struct ReviewTabs: View {
    let page: ReviewPage
    let state: ReviewBarState
    let room: BarRoom

    // Only the words.
    static let width = ReviewSection.allCases.reduce(0) {
        $0 + TextWidth.of($1.title, isMedium: true)
    }

    var body: some View {
        HStack(spacing: 0) { ForEach(ReviewSection.allCases, id: \.self, content: tab) }
            .fixedSize(horizontal: true, vertical: false)
    }

    private func tab(_ section: ReviewSection) -> some View {
        let command: ReviewCommand =
            switch section {
            case .overview: .overview
            case .feedback: .feedback
            case .files: .files
            case .checks: .checks
            }
        let isOn = page.section == section
        let mark = section == .checks ? page.checkMark : nil
        let count = page.count(section)
        let beside = room.marked.contains(section) ? BarLook.mark : 0
        return Button(section.title) {
            state.run(command)
        }
        .buttonStyle(ViewTabStyle(isOn: isOn, side: room.gap / 2, mark: beside))
        // It goes in the room beside the name, so the views stay where they are when it comes.
        .overlay(alignment: .trailing) {
            HStack(spacing: 0) {
                if let count, room.shows(count, in: section) {
                    Text("\(count)").font(QueueLook.font(.second))
                        .foregroundStyle(SoftLook.faint.color)
                        .fixedSize()
                }
                CheckMark(mark: mark)
            }
            .frame(width: BarLook.mark - BarLook.markGap, alignment: .leading)
            .padding(.trailing, room.gap / 2)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .help("\(section.title)  \(command.keyText ?? "")")
        .accessibilityLabel(section.title)
        .accessibilityValue(CheckMark.word(mark) ?? count.map { "\($0)" } ?? "")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct ViewTabStyle: ButtonStyle {
    let isOn: Bool
    let side: CGFloat
    // The room beside the name.
    let mark: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, look: self)
    }

    private struct Face: View {
        let configuration: Configuration
        let look: ViewTabStyle
        @State private var isPointed = false

        var body: some View {
            configuration.label
                .font(QueueLook.font(.name, .medium))
                .foregroundStyle(
                    (look.isOn || isPointed ? SoftLook.strong : SoftLook.second).color
                )
                .frame(maxHeight: .infinity)
                .overlay(alignment: .bottom) {
                    if look.isOn { Rectangle().fill(Look.accent.color).frame(height: Look.stripe) }
                }
                // The words are what you see, and what's between them is there to click too.
                .padding(.trailing, look.mark)
                .padding(.horizontal, look.side)
                .contentShape(.rect)
                .onHover { isPointed = $0 }
        }
    }
}

// The choices in the sheets and in the panel at the right.
struct TabStyle: ButtonStyle {
    let isOn: Bool

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, isOn: isOn)
    }

    private struct Face: View {
        let configuration: Configuration
        let isOn: Bool
        @State private var isPointed = false

        var body: some View {
            configuration.label
                .font(QueueLook.font(.name, .medium))
                .foregroundStyle((isOn || isPointed ? SoftLook.strong : SoftLook.second).color)
                .padding(.horizontal, 10)
                .frame(maxHeight: .infinity)
                .background(isOn ? Look.selected.color : .clear)
                .overlay(alignment: .bottom) {
                    if isOn { Rectangle().fill(Look.accent.color).frame(height: Look.stripe) }
                }
                .contentShape(.rect)
                .onHover { isPointed = $0 }
        }
    }
}

// Only what's failed or still running. That they've all passed is in Checks.
private struct CheckMark: View {
    let mark: PRQueueRow.Mark?

    static func word(_ mark: PRQueueRow.Mark?) -> String? {
        switch mark {
        case .failed: "Failed"
        case .running: "Running"
        case .passed, nil: nil
        }
    }

    var body: some View {
        switch mark {
        case .failed: StateIcon(state: .failed)
        case .running: StateIcon(state: .running)
        case .passed, nil: EmptyView()
        }
    }
}

// What's next for the pull request (MainAction).
struct MainButton: View {
    let action: MainAction
    let page: ReviewPage
    // The text is cut at this.
    let words: CGFloat?

    static func words(_ action: MainAction) -> CGFloat { TextWidth.of(action.text, isMedium: true) }

    static func width(_ action: MainAction) -> CGFloat {
        let count = action.count > 0 ? 8 + CountBox.width(action.count) : 0
        let icon = action.look == .startsAgent ? AgentLook.icon + AgentLook.gap : 0
        return words(action) + 2 * AgentLook.side + count + icon
    }

    var body: some View {
        Group {
            if action.look == .yours {
                button.buttonStyle(
                    LookButtonStyle(style: QueueLook.style, main: true, small: true))
            } else {
                button.buttonStyle(AgentButtonStyle(isSmall: true))
            }
        }
        .disabled(!action.isOn)
        .help(action.tip ?? (words == nil ? "" : action.text))
        .accessibilityLabel(
            action.count > 0 ? "\(action.text), \(action.count) not sent" : action.text)
    }

    private var button: some View {
        Button {
            page.press(action)
        } label: {
            HStack(spacing: action.look == .startsAgent ? AgentLook.gap : 8) {
                if action.look == .startsAgent { AgentIcon(icon: .agent, size: AgentLook.icon) }
                Text(action.text).frame(width: words)
                if action.count > 0 { CountBox(count: action.count) }
            }
        }
    }
}

private struct CountBox: View {
    let count: Int

    static func width(_ count: Int) -> CGFloat { max(TextWidth.of("\(count)") + 10, 16) }

    var body: some View {
        Text("\(count)").font(QueueLook.font(.second, .semibold))
            .padding(.horizontal, 5)
            .frame(minWidth: 16, minHeight: 16)
            .background(Look.controlEdge.color)
    }
}

// MARK: - Everything else

private struct MoreMenu: View {
    let page: ReviewPage
    let state: ReviewBarState

    var body: some View {
        Menu {
            MoreItems(page: page, state: state)
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(BarButtonStyle())
        .help("More")
        .accessibilityLabel("More")
    }
}

// What can't act now isn't there. Only Submit is, and says why.
struct MoreItems: View {
    let page: ReviewPage
    let state: ReviewBarState

    var body: some View {
        if let pr = page.pr, !page.showsTable {
            Section {
                Button(page.writing.isOwn ? "Submit comments" : "Submit review") {
                    state.run(.submit)
                }
                .keyboardShortcut(.return, modifiers: [.command, .shift])
                .disabled(!page.canSubmit)
                .help(page.submitHold ?? "")
                ForEach(page.otherActions, id: \.text) { action in
                    Button(action.text) { page.press(action) }.help(action.tip ?? "")
                }
                if !page.askOffer.people.isEmpty {
                    Button("Request review") { state.run(.requestReview) }
                }
                if page.branchOffer == .offered {
                    Button("Update branch") { state.run(.updateBranch) }
                }
                if page.notes.trouble == nil { Button("Add note") { state.addNote() } }
            }
            Section {
                if page.links.openOnGitHub != nil {
                    Button("Open on GitHub") { state.run(.openOnGitHub) }
                }
                if let read = page.facts.head?.value?.read {
                    if !read.headRef.isEmpty {
                        Button("Copy branch name") { page.links.copy(read.headRef) }
                    }
                    Button("Copy commit") { page.links.copy(read.head.hex) }
                        .badge(Text(verbatim: read.head.short))
                }
                // Only while something that went wrong hasn't worked since.
                if let show = page.links.showInLog(pr) {
                    Button("Show in Event log", action: show)
                }
            }
        }
        Section { Button("Keyboard shortcuts") { state.run(.shortcuts) } }
    }
}
