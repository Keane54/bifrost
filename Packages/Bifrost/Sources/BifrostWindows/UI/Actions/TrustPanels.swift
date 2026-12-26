// The trust panel (docs/behaviour/reviews.md, "Clones and trust"; PanelID.trust): a Bifrost panel
// with a chat terminal (TrustTerminal) that runs claude in one folder, so the real trust prompt of
// Claude Code shows to the user, who answers it. Bifrost never types into the terminal and never
// writes ~/.claude.json. The folder is the clone of a repository, for Reviews, or the folder of a
// New session that claude --bg refused, which works with Reviews off too.
//
// - The Trust button of the Reviews panel opens the panel for its repository. A new repository
//   closes the terminal of the old one first.
// - A New session asks through ask(_:), which waits until the panel is done with its folder: a
//   trust, the end of its claude or a close. The panel then closes and claude --bg judges again
//   (SessionStarter.runStart).
// - There's one trust panel. While a repository has it, a New session doesn't get it, and while a
//   New session has it, a Trust button only brings it to the front.
// - The terminal reads the trust when its output settles, when its claude ends and at each change
//   of ~/.claude.json. A trusted clone closes the terminal and the panel, ends its claude and
//   tells Reviews, which starts the work that waited.
// - A claude that ends before the trust leaves its last screen and offers Try again, for a
//   repository.
// - A close of the panel closes the terminal: its claude gets SIGHUP. Then the trust is read one
//   last time, so a trust that the user gave just before the close starts the waiting work. With
//   no trust that the read sees, the trust step still ended: Reviews gives the repository one
//   start, which claude judges (a trust that the read cannot see, for example).
// - A stop of Reviews (Watch GitHub off) closes the terminal and the panel of a repository.
import AppKit
import BifrostChat
import BifrostFoundation
import BifrostLayout
import BifrostLook
import BifrostSessions
import Observation
import SwiftUI

// What the trust panel needs of the rest. The shell sets the links to Reviews and to the window.
@MainActor
package final class TrustPanelLinks {
    // The trust run in the clone of a repository, the trust read of that clone, the change events
    // of ~/.claude.json, and the end of a trust step.
    package var openTrustRun: @MainActor (RepoName) async -> PTYRun? = { _ in nil }
    package var isTrusted: @MainActor (RepoName) async -> Bool = { _ in false }
    package var trustChanges: @MainActor () -> AsyncStream<Void> = { AsyncStream { $0.finish() } }
    package var trusted: @MainActor (RepoName) -> Void = { _ in }
    // The user closed the trust panel and the trust read sees no trust: the repository gets one
    // start, which claude judges.
    package var trustStepEnded: @MainActor (RepoName) -> Void = { _ in }
    // The layout of the window and the terminal font.
    // The ask says when somebody wanted the panel, so one that comes late leaves the keyboard.
    package var openPanel: @MainActor (PanelID, KeyboardHold.Ask) -> Void = { _, _ in }
    package var closePanel: @MainActor (PanelID) -> Void = { _ in }
    package var terminalFont: @MainActor () -> NSFont = {
        .monospacedSystemFont(ofSize: 13, weight: .regular)
    }

    package init() {}
}

@MainActor
@Observable
package final class TrustPanels: PanelBodiesPart {
    nonisolated package static let introText =
        "Files in this folder can run commands on your Mac. Accept below to trust them and start "
        + "waiting reviews, or close this window."
    nonisolated package static let newSessionText =
        "Files in this folder can run commands on your Mac. Accept below to trust them and start "
        + "the session. Closing this window keeps the prompt."
    nonisolated package static let pickText = "No folder is waiting for your trust."
    nonisolated package static let endedText = "Claude Code closed before the folder was trusted."
    nonisolated package static let tryAgainText = "Try again"

    nonisolated package static func openFailedText(_ repo: RepoName) -> String {
        "Bifrost couldn't open Claude Code in its copy of \(repo)."
    }
    nonisolated package static let newSessionFailedText =
        "Bifrost couldn't open Claude Code in this folder."

    // What the panel asks about.
    private enum Target: Equatable {
        case repository(RepoName)
        case newSession(RefusedFolder)
    }

    // The folder of the panel, or nil before the first one and after the end.
    private var target: Target?
    // The repository of the panel, or nil while it has none.
    package var repo: RepoName? {
        if case .repository(let repo) = target { return repo }
        return nil
    }
    // The terminal of the repository while it shows.
    package private(set) var terminal: TrustTerminal?
    // Why the terminal did not open, or nil.
    package private(set) var problem: String?

    @ObservationIgnored package let links: TrustPanelLinks
    // The trust step of a New session. The shell sets it once it has the PTYs.
    @ObservationIgnored package var newSession: StartTrust?
    // The end of the wait of ask(_:), while a New session has the panel.
    @ObservationIgnored private var endAsk: AsyncStream<Void>.Continuation?
    @ObservationIgnored private let look: PanelLook
    @ObservationIgnored private let clock: any Clock<Duration>
    @ObservationIgnored private var host: TrustBody?
    // Whether the terminal may take the keyboard when it's there. The shell gives it the window.
    @ObservationIgnored package let keyboard = KeyboardHold()
    // When somebody asked for the run: the Trust button, Try again or the New session.
    @ObservationIgnored private var asked: KeyboardHold.Ask?
    // The open of the terminal. A test waits for it.
    @ObservationIgnored package private(set) var opening: Task<Void, Never>?
    // The last trust read of a panel close. A test waits for it.
    @ObservationIgnored package private(set) var lastRead: Task<Void, Never>?
    // The header changed its height: the body lays out again.
    @ObservationIgnored fileprivate var headerChanged: @MainActor () -> Void = {}

    // clock runs the settle time of the trust read.
    package init(links: TrustPanelLinks, look: PanelLook, clock: any Clock<Duration>) {
        self.links = links
        self.look = look
        self.clock = clock
    }

    var metrics: CanvasMetrics { look.metrics }

    var style: PanelStyle {
        PanelStyle(metrics: look.metrics, transparency: look.panelTransparency)
    }

    // The Trust button of the repository: show the panel and open its terminal.
    package func open(_ repo: RepoName) {
        if case .newSession = target { return links.openPanel(.trust, keyboard.ask()) }
        begin(.repository(repo), since: keyboard.ask())
    }

    // Ask about the folder of a New session, and wait until the panel is done with it or the task
    // is cancelled. false: the panel already asks about a folder, so it only comes to the front.
    // start is when the New session was asked for.
    package func ask(_ refused: RefusedFolder, since start: KeyboardHold.Ask) async -> Bool {
        if target != nil {
            links.openPanel(.trust, start)
            return false
        }
        // A saved layout can hold the panel with nothing in it. It goes first, so that a close of
        // the panel in Fixed always lets go of its body.
        links.closePanel(.trust)
        let (done, end) = AsyncStream.makeStream(of: Void.self)
        endAsk = end
        begin(.newSession(refused), since: start)
        for await _ in done {}
        return true
    }

    // Try again after claude ended or the open failed.
    package func tryAgain() {
        if let target { begin(target, since: keyboard.ask()) }
    }

    // True while the panel asks about a folder.
    package var isAsking: Bool { target != nil }

    // Reviews stopped: the terminal of a repository closes (its claude gets SIGHUP), and the panel
    // closes. The folder of a New session stays.
    package func reviewsStopped() {
        if case .newSession = target { return }
        closeTerminal()
        target = nil
        problem = nil
        if host != nil { links.closePanel(.trust) }
    }

    private func begin(_ target: Target, since ask: KeyboardHold.Ask) {
        closeTerminal()
        self.target = target
        asked = ask
        problem = nil
        links.openPanel(.trust, ask)
        opening = Task { [weak self] in await self?.start(target) }
    }

    // MARK: - PanelBodiesPart

    package func body(for panel: PanelID) -> NSView? {
        guard panel == .trust else { return nil }
        if let host { return host }
        let host = TrustBody(header: NSHostingView(rootView: TrustHeader(panels: self)))
        host.show(terminal?.view)
        headerChanged = { [weak host] in host?.needsLayout = true }
        self.host = host
        return host
    }

    // The panel closed: its terminal closes, and claude gets SIGHUP. Then the trust of its
    // repository is read one last time, or the New session goes on.
    package func releaseBody(for panel: PanelID) {
        guard panel == .trust else { return }
        let closed = repo
        closeTerminal()
        target = nil
        problem = nil
        host = nil
        finishAsk()
        guard let closed else { return }
        let links = links
        lastRead = Task {
            if await links.isTrusted(closed) {
                links.trusted(closed)
            } else {
                links.trustStepEnded(closed)
            }
        }
    }

    // MARK: - The terminal

    private func start(_ target: Target) async {
        let (links, newSession) = (links, newSession)
        let run: PTYRun?
        let check: @MainActor () async -> Bool
        switch target {
        case .repository(let repo):
            run = await links.openTrustRun(repo)
            check = { await links.isTrusted(repo) }
        case .newSession(let refused):
            // claude just refused the folder, so an entry that was there then doesn't count. A
            // file that can't be read gives no answer, and the panel stays until the user closes
            // it.
            let before = await newSession?.entries(refused)
            run = await newSession?.open(refused)
            check = {
                guard let before, let now = await newSession?.entries(refused) else {
                    return false
                }
                return !now.isSubset(of: before)
            }
        }
        guard self.target == target, !Task.isCancelled else {
            run?.close()
            return
        }
        guard let run else {
            problem = repo.map(Self.openFailedText) ?? Self.newSessionFailedText
            return
        }
        let triggers = repo == nil ? newSession?.changes() : links.trustChanges()
        let terminal = TrustTerminal(
            run: run, check: check, triggers: triggers ?? AsyncStream { $0.finish() },
            onTrusted: { [weak self] in self?.finished(target) },
            onEnded: { [weak self] in
                if case .newSession = target { self?.finished(target) }
            }, font: links.terminalFont(), clock: clock)
        self.terminal = terminal
        host?.show(terminal.view, takesKeyboard: !keyboard.stays(since: asked))
    }

    // The trust step ended: Reviews starts the work that waited, or the New session goes on, and
    // the panel closes.
    private func finished(_ target: Target) {
        terminal = nil
        self.target = nil
        host?.show(nil)
        if case .repository(let repo) = target { links.trusted(repo) }
        links.closePanel(.trust)
        finishAsk()
    }

    private func finishAsk() {
        endAsk?.finish()
        endAsk = nil
    }

    private func closeTerminal() {
        opening?.cancel()
        opening = nil
        terminal?.close()
        terminal = nil
        host?.show(nil)
    }
}

// The body of the trust panel: the header line on top, and the terminal under it.
final class TrustBody: NSView {
    private let header: NSView
    private var terminalView: NSView?

    init(header: NSView) {
        self.header = header
        super.init(frame: .zero)
        addSubview(header)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    // Show the terminal view, or none. With takesKeyboard, a new terminal gets the keyboard. An
    // Enter in it can trust the folder, so it never gets one that was meant for a chat.
    func show(_ view: NSView?, takesKeyboard: Bool = false) {
        guard view !== terminalView else { return }
        terminalView?.removeFromSuperview()
        terminalView = view
        if let view {
            addSubview(view)
            if takesKeyboard { window?.makeFirstResponder(view) }
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let height = header.fittingSize.height
        header.frame = CGRect(x: 0, y: 0, width: bounds.width, height: height)
        terminalView?.frame = CGRect(
            x: 8, y: height, width: max(bounds.width - 16, 0),
            height: max(bounds.height - height - 8, 0))
    }
}

// The line over the terminal: what to do, why the terminal is not there, or Try again.
private struct TrustHeader: View {
    let panels: TrustPanels

    var body: some View {
        let style = panels.style
        let metrics = panels.metrics
        VStack(alignment: .leading, spacing: metrics.points(4)) {
            Text(text)
                .foregroundStyle(ThemeTokens.textDim.color)
                .fixedSize(horizontal: false, vertical: true)
            if offersTryAgain {
                Button(TrustPanels.tryAgainText) { panels.tryAgain() }
                    .buttonStyle(RowButtonStyle(tone: .plain, style: style))
                    .focusable(false)
            }
        }
        .font(style.font(11))
        .padding(.horizontal, metrics.points(12))
        .padding(.vertical, metrics.points(6))
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { _ in
            panels.headerChanged()
        }
    }

    private var text: String {
        if let problem = panels.problem { return problem }
        if !panels.isAsking { return TrustPanels.pickText }
        if panels.terminal?.state == .ended { return TrustPanels.endedText }
        return panels.repo == nil ? TrustPanels.newSessionText : TrustPanels.introText
    }

    private var offersTryAgain: Bool {
        panels.problem != nil || panels.terminal?.state == .ended
    }
}
