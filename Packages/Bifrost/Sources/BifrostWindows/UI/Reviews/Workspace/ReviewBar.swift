// The bar at the top of the review window: what you can do with the list over the queue, and the
// open pull request with its three views over the rest (docs/behaviour/review-window.md, "The bar
// and the panels"). The window's three buttons are the Mac's own, at the place it gives them, which
// is why the bar is as high as an empty compact toolbar.
import AppKit
import BifrostLook
import BifrostReviews
import SwiftUI

enum BarLook {
    static let height: CGFloat = 40
    // What the window's own three buttons take.
    static let lights: CGFloat = 80
    // Where the bar gets too tight for the title of the pull request, and for its repository.
    static let titleWidth: CGFloat = 760
    static let repoWidth: CGFloat = 620
}

// What the bars know about the window.
@MainActor
@Observable
final class ReviewBarState {
    var isListHidden = false
    var isNotesOpen = false
    // The window's buttons are away then.
    var isFullScreen = false
    @ObservationIgnored var run: (ReviewCommand) -> Void = { _ in }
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

private struct BarSurface: ViewModifier {
    let state: ReviewBarState
    @Environment(\.appearsActive) private var isActive

    func body(content: Content) -> some View {
        content
            .tracking(QueueLook.tracking)
            .frame(maxWidth: .infinity)
            .frame(height: BarLook.height)
            .background {
                Look.raised.color
                    .gesture(WindowDragGesture())
                    .simultaneousGesture(
                        TapGesture(count: 2).onEnded { state.doubleClicked() })
            }
            .overlay(alignment: .bottom) { HairLine() }
            .overlay(alignment: .top) {
                Rectangle().fill((isActive ? Look.accent : Look.accentQuiet).color)
                    .frame(height: 1).accessibilityHidden(true)
            }
    }
}

// MARK: - Over the queue

struct QueueBar: View {
    let page: ReviewPage
    let state: ReviewBarState

    var body: some View {
        HStack(spacing: 4) {
            ListButton(state: state)
            Spacer(minLength: 0)
            BarButton("All pull requests", "tablecells", key: "0") { state.run(.allPullRequests) }
            FilterMenu(page: page)
            LookAgainButton(page: page, state: state)
        }
        .padding(.leading, state.leading)
        .padding(.trailing, 8)
        .modifier(BarSurface(state: state))
    }
}

private struct ListButton: View {
    let state: ReviewBarState

    var body: some View {
        BarButton("Pull requests", "sidebar.leading", key: "Q") { state.run(.pullRequests) }
    }
}

private struct LookAgainButton: View {
    let page: ReviewPage
    let state: ReviewBarState

    var body: some View {
        let updated = QueueFoot.updated(page.list, now: page.now, zone: page.zone)
        BarButton("Refresh", "arrow.clockwise", tip: updated.map { "\($0). Refresh" }) {
            state.run(.refresh)
        }
        .disabled(page.list.phase != .on || page.list.isRefreshing)
    }
}

private struct FilterMenu: View {
    @Bindable var page: ReviewPage

    var body: some View {
        Menu {
            Toggle("New", isOn: $page.onlyNew)
            Divider()
            Picker("Repository", selection: $page.repo) {
                Text("All repositories").tag(RepoName?.none)
                ForEach(page.list.queue.repos, id: \.name) { repo in
                    Text(repo.title).tag(RepoName?.some(repo.name))
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
        }
        .menuIndicator(.hidden)
        .menuStyle(.button)
        .buttonStyle(BarButtonStyle(isOn: page.onlyNew || page.repo != nil))
        .help("Filter")
        .accessibilityLabel("Filter")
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
                .foregroundStyle((isOn || isLit ? Look.strong : Look.second).color)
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
        .padding(.trailing, 12)
        .modifier(BarSurface(state: state))
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
    }

    private var all: some View {
        HStack(spacing: 8) {
            Text("Pull requests").font(QueueLook.font(.heading)).foregroundStyle(Look.strong.color)
            Spacer(minLength: 0)
            SearchBoxView(box: search, text: page.search).frame(maxWidth: 280)
            LookAgainButton(page: page, state: state)
            MoreMenu(page: page, state: state)
        }
        .padding(.leading, state.leading + 12)
    }

    private var open: some View {
        HStack(spacing: 10) {
            HStack(spacing: 14) {
                if state.isListHidden { ListButton(state: state) }
                title
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if page.pr != nil {
                ReviewTabs(page: page, state: state)
                HStack(spacing: 8) {
                    SubmitButton(page: page, state: state)
                    MoreMenu(page: page, state: state)
                    BarButton(
                        "Conversations, draft and private notes", "sidebar.trailing", key: "P",
                        isOn: state.isNotesOpen
                    ) {
                        state.run(.notes)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.leading, state.isListHidden ? state.leading : 20)
    }

    @ViewBuilder private var title: some View {
        if let pr = page.pr {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 7) {
                    if width > BarLook.repoWidth {
                        Text(pr.repo.name).font(QueueLook.font(.name, .semibold))
                            .foregroundStyle(Look.text.color)
                    }
                    Text(verbatim: "#\(pr.number)").fixedSize()
                }
                .font(QueueLook.font(.name))
                // Overview has the title itself, in large.
                if page.section != .overview || page.isPageOpen, width > BarLook.titleWidth,
                    let title = page.row?.title
                {
                    Text(title).font(QueueLook.font(.second)).help(title)
                }
            }
            .foregroundStyle(Look.second.color)
            .lineLimit(1)
        }
    }
}

private struct ReviewTabs: View {
    let page: ReviewPage
    let state: ReviewBarState

    var body: some View {
        HStack(spacing: 0) {
            ForEach(ReviewSection.allCases, id: \.self) { section in
                if section != .overview {
                    Rectangle().fill(Look.hairline.color).frame(width: 1)
                }
                tab(section)
            }
        }
        .frame(height: 24)
        .padding(1)
        .overlay { Rectangle().strokeBorder(Look.controlEdge.color).allowsHitTesting(false) }
        .fixedSize()
    }

    private func tab(_ section: ReviewSection) -> some View {
        let command: ReviewCommand =
            switch section {
            case .overview: .overview
            case .files: .files
            case .checks: .checks
            }
        let isOn = page.section == section
        return Button {
            state.run(command)
        } label: {
            HStack(spacing: 6) {
                Text(section.title)
                if section == .checks { CheckMark(mark: page.checkMark) }
            }
        }
        .buttonStyle(TabStyle(isOn: isOn))
        .help("\(section.title)  \(command.keyText ?? "")")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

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
                .foregroundStyle((isOn || isPointed ? Look.strong : Look.second).color)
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

    var body: some View {
        switch mark {
        case .failed:
            Image(systemName: "xmark.circle.fill").foregroundStyle(Look.failed.color)
                .accessibilityLabel("Failed")
        case .running:
            StateIcon(state: .running, size: 12)
                .accessibilityElement().accessibilityLabel("Running").accessibilityHidden(false)
        case .passed, nil: EmptyView()
        }
    }
}

private struct SubmitButton: View {
    let page: ReviewPage
    let state: ReviewBarState

    var body: some View {
        if let pr = page.pr {
            let saved = page.links.saved(pr)
            let isOwn = page.writing.isOwn
            let ready = QueueRow.Unsent(saved)?.ready ?? 0
            let sending = saved.submissionCount?.text
            // On your own there's nothing to submit until you've written something.
            if !page.isUnread, !isOwn || ready > 0 || sending != nil {
                Button {
                    state.run(.submit)
                } label: {
                    HStack(spacing: 8) {
                        Text(
                            sending ?? (isOwn ? "Submit comments\u{2026}" : "Submit review\u{2026}")
                        )
                        if sending == nil, ready > 0 { CountBox(count: ready) }
                    }
                }
                // Overview and the page for a fix have a main button of their own.
                .buttonStyle(
                    LookButtonStyle(
                        style: QueueLook.style,
                        main: page.section != .overview && !page.isPageOpen)
                )
                .disabled(!page.canSubmit)
                .help(
                    page.submitHold
                        ?? "\(page.writing.submitTitle)  \(ReviewCommand.submit.keyText ?? "")")
                .accessibilityLabel(page.writing.submitTitle)
            }
        }
    }
}

private struct CountBox: View {
    let count: Int

    var body: some View {
        Text("\(count)").font(QueueLook.font(.second, .semibold))
            .padding(.horizontal, 5)
            .frame(minWidth: 16, minHeight: 16)
            .background(Look.controlEdge.color)
    }
}

private struct MoreMenu: View {
    let page: ReviewPage
    let state: ReviewBarState

    var body: some View {
        Menu {
            Button("Open on GitHub") { state.run(.openOnGitHub) }
                .disabled(page.pr == nil || page.links.openOnGitHub == nil || page.showsTable)
            Button("Keyboard shortcuts") { state.run(.shortcuts) }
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
