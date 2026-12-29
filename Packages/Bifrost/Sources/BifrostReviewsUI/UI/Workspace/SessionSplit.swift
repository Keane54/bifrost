// The agent's session with the open pull request (docs/behaviour/review-window.md, "The session"):
// under the code, or at its side when you've moved it there and there's room. The chat in it is the
// main window's own view, lent by the shell (SessionSeat).
import AppKit
import BifrostFoundation
import BifrostKeyboard
import BifrostLook
import BifrostReviews
import BifrostSessions
import SwiftUI

// A plain split view, as the Mac's split view controller doesn't get its sizes right when it goes
// from one direction to the other.
@MainActor
final class SessionSplit: NSViewController, NSSplitViewDelegate {
    static let usualWidth = 432.0
    static let leastWidth = 320.0
    static let leastHeight = 170.0
    // What stays for the code beside it.
    static let leastCode = 240.0
    // How much of the height it gets until you drag its edge.
    static let share = 0.44

    let pane: SessionPane
    private let page: ReviewPage
    private let content: ReviewContent
    private let split = HairSplitView()
    // The size it was given last, so one you've dragged can be told.
    private var given: Double?
    private var isBeside: Bool { split.isVertical }

    init(page: ReviewPage, content: ReviewContent) {
        self.page = page
        self.content = content
        pane = SessionPane(page: page)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        split.isVertical = false
        split.delegate = self
        for child in [content, pane] {
            addChild(child)
            split.addArrangedSubview(child.view)
        }
        pane.view.isHidden = true
        view = split
    }

    // width: how wide at the side. nil: under the code.
    func show(_ session: SessionID?, width: Double?) {
        let beside = width != nil
        if session != pane.session || beside != isBeside { keepSize() }
        guard let session else {
            pane.show(nil)
            if isViewLoaded, !pane.view.isHidden {
                pane.view.isHidden = true
                split.adjustSubviews()
            }
            return
        }
        if beside != isBeside {
            split.isVertical = beside
            given = nil
        }
        if pane.view.isHidden {
            pane.view.isHidden = false
            given = nil
        }
        // One that no longer fits at the side gets smaller. A larger window leaves it as it is.
        if given == nil || width.map({ size > $0 }) == true { give(width) }
        pane.show(session)
    }

    private var size: Double {
        Double(isBeside ? pane.view.frame.width : pane.view.frame.height)
    }

    private func give(_ width: Double?) {
        view.window?.layoutIfNeeded()
        let whole = Double(isBeside ? split.bounds.width : split.bounds.height)
        guard whole > 0 else { return }
        let wanted =
            width ?? page.files.choices.sessionHeight ?? (whole * Self.share).rounded()
        split.adjustSubviews()
        split.setPosition(whole - wanted - split.dividerThickness, ofDividerAt: 0)
        given = size
    }

    // The size you've dragged it to is the one it opens with next time.
    private func keepSize() {
        guard let given, !pane.view.isHidden else { return }
        guard size > 0, abs(size - given) > 1 else { return }
        if isBeside {
            page.files.choices.sessionWidth = size
        } else {
            page.files.choices.sessionHeight = size
        }
    }

    // MARK: - The divider

    func splitView(
        _ split: NSSplitView, constrainMinCoordinate proposed: CGFloat, ofSubviewAt index: Int
    ) -> CGFloat {
        isBeside ? Self.leastCode : 160
    }

    func splitView(
        _ split: NSSplitView, constrainMaxCoordinate proposed: CGFloat, ofSubviewAt index: Int
    ) -> CGFloat {
        isBeside
            ? split.bounds.width - Self.leastWidth - split.dividerThickness
            : split.bounds.height - Self.leastHeight - split.dividerThickness
    }

    // A window of another size is for the code, as long as there's enough of that.
    func splitView(_ split: NSSplitView, shouldAdjustSizeOfSubview view: NSView) -> Bool {
        view !== pane.view
    }
}

// The session's head, the chat, and a line about what a message is for.
@MainActor
final class SessionPane: NSViewController {
    static let headHeight = 34.0

    private let page: ReviewPage
    private let seat = ChatSeat()
    private(set) var session: SessionID?

    init(page: ReviewPage) {
        self.page = page
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func loadView() {
        let view = FilledView(SoftLook.page)
        let head = NSHostingView(rootView: SessionHead(page: page))
        let foot = NSHostingView(rootView: SessionFoot(page: page))
        head.sizingOptions = []
        foot.sizingOptions = [.intrinsicContentSize]
        for part in [head, seat, foot] {
            part.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(part)
            NSLayoutConstraint.activate([
                part.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                part.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            ])
        }
        // A pane that's folded has no height at all.
        let bottom = foot.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        bottom.priority = .init(999)
        foot.setContentHuggingPriority(.required, for: .vertical)
        foot.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            head.topAnchor.constraint(equalTo: view.topAnchor),
            head.heightAnchor.constraint(equalToConstant: Self.headHeight),
            seat.topAnchor.constraint(equalTo: head.bottomAnchor),
            foot.topAnchor.constraint(equalTo: seat.bottomAnchor),
            bottom,
        ])
        self.view = view
    }

    // One session's chat goes before the next one comes, so there's never more than one here.
    func show(_ new: SessionID?) {
        guard new != session else { return }
        if let session {
            seat.chat = nil
            self.session = nil
            page.links.seat?.leave(session)
        }
        guard let new, let chat = page.links.seat?.take(new) else { return }
        session = new
        view.layoutSubtreeIfNeeded()
        seat.chat = chat
    }

    func focus() {
        if let session { page.links.seat?.focus(session) }
    }

    var hasFocus: Bool {
        guard isViewLoaded, let focus = view.window?.firstResponder as? NSView else { return false }
        return focus.isDescendant(of: view)
    }
}

// Where the chat's view goes. The main window sets the frame of the same view by hand, so this does
// as well, and it only takes out a view that's still here.
private final class ChatSeat: NSView {
    private static let side = 10.0

    var chat: NSView? {
        didSet {
            if let old = oldValue, old !== chat, old.superview === self {
                old.removeFromSuperview()
            }
            guard let chat else { return }
            addSubview(chat)
            place()
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        place()
    }

    private func place() {
        guard let chat, chat.superview === self else { return }
        chat.frame = NSRect(
            x: Self.side, y: 0, width: max(0, bounds.width - Self.side),
            height: max(0, bounds.height - 6))
    }
}

struct SessionHead: View {
    let page: ReviewPage

    var body: some View {
        // The words of the button go before the ones that say how the session is.
        ViewThatFits(in: .horizontal) {
            row(hasWords: true)
            row(hasWords: false)
        }
        .padding(.leading, 13)
        .padding(.trailing, 7)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SoftLook.band.color)
        .overlay(alignment: .bottom) { HairLine() }
        .tracking(QueueLook.tracking)
    }

    private func row(hasWords: Bool) -> some View {
        let state = page.session?.state ?? .idle
        return HStack(spacing: 8) {
            AgentIcon(icon: icon(state), size: AgentLook.icon)
            Text(AgentText.sessionTitle(isYours: page.row?.isYours == true))
                .font(QueueLook.font(.name, .semibold)).foregroundStyle(SoftLook.strong.color)
                .fixedSize()
            Text(page.sessionListens ? AgentText.listening : AgentText.state(state))
                .font(QueueLook.font(.note)).foregroundStyle(SoftLook.second.color)
                .fixedSize()
            Spacer(minLength: 4)
            if hasWords {
                Button(AgentText.toMain) { page.openInMainWindow() }
                    .buttonStyle(WordButtonStyle())
                    .font(QueueLook.font(.note))
                    .fixedSize()
                    .padding(.trailing, 4)
            } else {
                button(AgentText.toMain, "macwindow") { page.openInMainWindow() }
            }
            HStack(spacing: 2) {
                let place = page.sessionPlace
                button(
                    place.isBeside ? AgentText.toBottom : AgentText.toSide,
                    place.isBeside ? "rectangle.split.1x2" : "rectangle.split.2x1",
                    tip: place.canMove ? nil : AgentText.noRoom
                ) { page.moveSession() }
                .disabled(!place.canMove)
                button(AgentText.closeSession, "xmark") { page.closeSession() }
            }
        }
    }

    private func button(
        _ name: String, _ symbol: String, tip: String? = nil, _ act: @escaping () -> Void
    ) -> some View {
        Button(action: act) { Image(systemName: symbol) }
            .buttonStyle(BarButtonStyle())
            .help(tip ?? name)
            .accessibilityLabel(name)
    }

    private func icon(_ state: SessionState) -> AgentWork.Icon {
        switch state {
        case .working: .running
        case .needsYou: .needsYou
        case .error: .failed
        case .idle, .parked: .agent
        }
    }
}

struct SessionFoot: View {
    let page: ReviewPage

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let update = page.findingsUpdate { UpdateBox(update: update, page: page) }
            if let line = page.sessionTrouble ?? hint {
                Text(line).font(QueueLook.font(.note))
                    .foregroundStyle(
                        (page.sessionTrouble == nil ? SoftLook.second : Look.needsYou).color
                    )
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 13)
                    .padding(.bottom, 9)
                    .textSelection(.enabled)
            }
        }
    }

    // The box says it already.
    private var hint: String? {
        guard page.findingsUpdate == nil, let work = page.agentWork else { return nil }
        return AgentText.hint(work, isYours: page.row?.isYours == true)
    }
}

// What the findings don't have yet, or what came of the last update.
private struct UpdateBox: View {
    let update: FindingsUpdate
    let page: ReviewPage

    var body: some View {
        // At the side there's no room for both on one line. The pane asks for the height without
        // saying how wide it is, so this can't be left to what fits.
        Group {
            if page.sessionPlace.isBeside {
                VStack(alignment: .leading, spacing: 8) {
                    words
                    button
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(spacing: 10) {
                    words
                    Spacer(minLength: 0)
                    button
                }
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 7)
        .background(Look.agent.opacity(0.09).color)
        .overlay {
            Rectangle().strokeBorder(Look.agent.opacity(0.33).color).accessibilityHidden(true)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 9)
        .accessibilityElement(children: .contain)
    }

    private var words: some View {
        Text(AgentText.says(update, hasNews: page.hasNews(since: update)))
            .font(QueueLook.font(.note))
            .foregroundStyle((update.hasFailed ? Look.needsYou : SoftLook.text).color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var button: some View {
        Button(AgentText.update) { page.updateFindings() }
            .buttonStyle(AgentButtonStyle(isSmall: true))
            .disabled(!update.canStart)
            .fixedSize()
    }
}
