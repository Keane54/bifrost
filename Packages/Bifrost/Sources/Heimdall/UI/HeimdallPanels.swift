import AppKit
import BifrostFoundation
import BifrostKeyboard
import BifrostLayout
import BifrostLook
import BifrostSessions
import Observation
import SwiftUI

// What the user has given the Discuss request that shows: their prompt, the folder they chose,
// the line under the folder after a start that didn't go, the card they copied last, and whether
// their start is under way. It belongs to one desk item, so the next request starts empty.
package struct DiscussForm: Equatable {
    package let item: DeskItem.ID
    package var prompt = ""
    package var folder: URL?
    package var problem: String?
    package var copied: Int?
    package var starting = false
}

// The body of Heimdall's own panel, which shows the one approval or Discuss request the desk
// holds, or says nothing's waiting. Every click hands back the id of the item it was drawn for,
// so a click that lands after its item has gone does nothing, even when the next item looks the
// same. An answer that comes too soon after its approval first showed is ignored too, so the
// second click of a double-click on Allow can't answer the approval that comes up under it.
// Closing the panel releases the body, which tells the desk, and the desk answers No to its
// approvals and cancels a Discuss request, but a start that's already under way goes on.
@MainActor
@Observable
package final class HeimdallPanels: PanelBodiesPart {
    // How long an approval shows before Allow or Don't allow counts.
    package static let settle = Duration.milliseconds(500)

    @ObservationIgnored package let desk: HeimdallDesk
    @ObservationIgnored private let style: @MainActor () -> PanelStyle
    @ObservationIgnored private let chooseFolder: @MainActor () async -> URL?
    @ObservationIgnored private let pasteboard: NSPasteboard
    @ObservationIgnored private let home: String
    @ObservationIgnored private var host: NSView?
    @ObservationIgnored private let timeline: Timeline
    // The item the panel last drew, and when it first drew it.
    @ObservationIgnored private var seen: (item: DeskItem.ID, at: Duration)?
    // The form of the Discuss request the user last gave something to.
    private var held: DiscussForm?

    // style gives the panel style at the Interface scale and reads observed values, so the body
    // follows its changes. chooseFolder asks the user for the folder a Discuss session starts in,
    // and home is the home folder, which the panel shows as "~". clock times how long an
    // approval has shown.
    package init(
        desk: HeimdallDesk, style: @escaping @MainActor () -> PanelStyle,
        chooseFolder: @escaping @MainActor () async -> URL?, home: String,
        clock: any Clock<Duration> = ContinuousClock(), pasteboard: NSPasteboard = .general
    ) {
        self.desk = desk
        self.style = style
        self.chooseFolder = chooseFolder
        self.home = home
        timeline = Timeline(clock)
        self.pasteboard = pasteboard
    }

    // The item to draw now. The view reads it as it draws, so the first read of an item is when
    // it first shows.
    var shownItem: DeskItem? {
        let current = desk.current
        if let current, seen?.item != current.id { seen = (current.id, timeline.now()) }
        return current
    }

    // The item the panel last drew, for the tests.
    var seenItem: DeskItem.ID? { seen?.item }

    package func body(for panel: PanelID) -> NSView? {
        guard panel == .heimdall else { return nil }
        if let host { return host }
        let host = PassiveHostingView(rootView: HeimdallPanelView(panels: self, style: style))
        host.identifier = FocusMark.control
        host.sizingOptions = []
        self.host = host
        return host
    }

    package func releaseBody(for panel: PanelID) {
        guard panel == .heimdall, host != nil else { return }
        host = nil
        held = nil
        desk.panelClosed()
    }

    // MARK: Approvals

    // Answers the approval the user clicked on, once it has shown for settle.
    package func answer(_ allow: Bool, item: DeskItem.ID) {
        guard let seen, seen.item == item, timeline.now() - seen.at >= Self.settle else { return }
        desk.answer(allow, item: item)
    }

    // MARK: Discuss

    // The form of the item, which is empty until the user gives it something.
    package func form(for item: DeskItem.ID) -> DiscussForm {
        if let held, held.item == item { return held }
        return DiscussForm(item: item)
    }

    // The prompt as the user typed or pasted it, without the characters that show nothing or
    // turn text around, so the field shows exactly what the session will get. Tab and LF stay.
    package func setPrompt(_ text: String, item: DeskItem.ID) {
        guard showsDiscuss(item), !form(for: item).starting else { return }
        edit(item) { $0.prompt = cleanText(text, lines: true) }
    }

    // Asks the user for a folder. A new folder clears the line under the old one.
    package func choose(item: DeskItem.ID) async {
        guard showsDiscuss(item), !form(for: item).starting else { return }
        guard let folder = await chooseFolder(), showsDiscuss(item), !form(for: item).starting
        else { return }
        edit(item) {
            $0.folder = folder
            $0.problem = nil
        }
    }

    // Puts the card's text on the pasteboard exactly as the module gave it, LF and tab included.
    package func copy(card index: Int, item: DeskItem.ID) {
        guard case .discuss(let ask)? = kind(of: item), ask.request.cards.indices.contains(index)
        else { return }
        pasteboard.clearContents()
        pasteboard.setString(ask.request.cards[index].text, forType: .string)
        edit(item) { $0.copied = index }
    }

    // Start session needs a prompt with something in it and a folder, and no start under way.
    package func canStart(item: DeskItem.ID) -> Bool {
        let given = form(for: item)
        return !given.starting && given.folder != nil && DiscussRules.prompt(given.prompt) != nil
    }

    // Starts the session, and while it's under way every control of the form is off. A refused
    // folder, or a start refused before the session launched, leaves the request showing with the
    // reason under the folder. The start runs in the desk, so a close meanwhile doesn't stop it.
    package func start(item: DeskItem.ID) async {
        let current = form(for: item)
        guard showsDiscuss(item), canStart(item: item), let folder = current.folder else { return }
        edit(item) {
            $0.starting = true
            $0.problem = nil
        }
        let result = await desk.startDiscuss(prompt: current.prompt, folder: folder, item: item)
        guard var form = held, form.item == item else { return }
        // A request that's gone, started or closed, keeps nothing.
        guard showsDiscuss(item) else {
            held = nil
            return
        }
        form.starting = false
        switch result {
        case .folderRefused: form.problem = DiscussRules.folderRefusal
        case .refused(let refusal): form.problem = refusal.message
        case .started, .noPrompt, .nothingOpen: break
        }
        held = form
    }

    package func cancel(item: DeskItem.ID) {
        guard !form(for: item).starting else { return }
        desk.cancelDiscuss(item: item)
    }

    // The folder as the panel shows it: the home folder as "~", no "/" at the end, and nothing
    // that could turn the rest of the line around.
    func shown(folder path: String) -> String {
        var safe = withoutHiddenCharacters(path)
        while safe.count > 1 && safe.hasSuffix("/") { safe.removeLast() }
        let root = home.count > 1 && home.hasSuffix("/") ? String(home.dropLast()) : home
        guard root.count > 1, root.hasPrefix("/") else { return safe }
        if safe == root { return "~" }
        guard safe.hasPrefix(root + "/") else { return safe }
        return "~" + safe.dropFirst(root.count)
    }

    private func kind(of item: DeskItem.ID) -> DeskItem.Kind? {
        guard let current = desk.current, current.id == item else { return nil }
        return current.kind
    }

    private func showsDiscuss(_ item: DeskItem.ID) -> Bool {
        guard case .discuss? = kind(of: item) else { return false }
        return true
    }

    private func edit(_ item: DeskItem.ID, _ change: (inout DiscussForm) -> Void) {
        var changed = form(for: item)
        change(&changed)
        held = changed
    }
}
