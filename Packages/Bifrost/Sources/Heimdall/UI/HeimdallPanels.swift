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

// What the channel picker that shows holds: Slack's list once it's loaded, in one value with the
// workspace it's from and the channels the module reads there, the channels ticked, the module's
// own first and then in the order the user ticked them, and the search. It belongs to one desk
// item, so the next picker starts from its own module's channels.
package struct ChannelForm: Equatable {
    package enum List: Equatable {
        case loading
        case loaded(ChannelChoices)
        // Slack didn't hand the list over, so the picker offers Try again.
        case failed
        // Slack isn't connected, so the picker offers Settings, where it connects.
        case notConnected
    }

    package let item: DeskItem.ID
    package var list = List.loading
    // The id of the workspace the ticks are for, nil until a list has loaded. It outlives the list,
    // so the next one can tell whether they still count. Whatever shows or saves goes by the
    // list's.
    fileprivate var tickedIn: String?
    package var ticked: [String] = []
    package var search = ""
}

// One line of the picker's list: a public channel's name with # in front, or the id of a
// channel the module reads that Slack's list doesn't have any more, which stays at the top, so a
// Save never drops it without the user seeing.
package struct ChannelRow: Equatable, Identifiable {
    package let id: String
    package let label: String
    package let ticked: Bool
}

// What the channel picker reaches outside Heimdall's panel: whether Slack's connected, which the
// picker reads as it draws so the list loads again once the user connects, what a module can be
// given in the workspace that's connected, and Settings > Modules, where Slack connects.
package struct ChannelPickerLinks {
    package let connected: @MainActor () -> Bool
    package let channels:
        @MainActor (_ module: String) async -> Result<ChannelChoices, SlackProblem>
    package let openSettings: @MainActor () -> Void

    package init(
        connected: @escaping @MainActor () -> Bool,
        channels:
            @escaping @MainActor (_ module: String) async -> Result<ChannelChoices, SlackProblem>,
        openSettings: @escaping @MainActor () -> Void
    ) {
        self.connected = connected
        self.channels = channels
        self.openSettings = openSettings
    }

    // A panel with no Slack, whose picker only ever says to connect it.
    package static var none: ChannelPickerLinks {
        ChannelPickerLinks(
            connected: { false }, channels: { _ in .failure(.notConnected) }, openSettings: {})
    }
}

// The body of Heimdall's own panel, which shows the one approval, channel picker, Discuss
// request, link confirm, refused link's notice or offer to clear a module's data the desk holds,
// or says nothing's waiting. Every click hands back the id of the item it was drawn for, so a
// click that lands after its item has gone does nothing, even when the next item looks the same.
// An answer that comes too soon after its approval, picker, link confirm or clear offer first
// showed is ignored too, so the second click of a double-click on Allow can't answer the
// approval, save the picker, open the link or clear the data that comes up under it. Closing the
// panel releases the body, which tells the desk, and the desk answers No to its approvals,
// cancels its pickers, link confirms and a Discuss request and keeps the data its clear offers
// were about, but a start that's already under way goes on.
@MainActor
@Observable
package final class HeimdallPanels: PanelBodiesPart {
    // How long an approval or a channel picker shows before its buttons count.
    package static let settle = Duration.milliseconds(500)

    @ObservationIgnored package let desk: HeimdallDesk
    @ObservationIgnored private let style: @MainActor () -> PanelStyle
    @ObservationIgnored private let chooseFolder: @MainActor () async -> URL?
    // Not private, so the shell's tests can check where the links it gave go.
    @ObservationIgnored let picker: ChannelPickerLinks
    @ObservationIgnored private let pasteboard: NSPasteboard
    @ObservationIgnored private let home: String
    @ObservationIgnored private var host: NSView?
    @ObservationIgnored private let timeline: Timeline
    // The item the panel last drew, and when it first drew it.
    @ObservationIgnored private var seen: (item: DeskItem.ID, at: Duration)?
    // The form of the Discuss request the user last gave something to.
    private var held: DiscussForm?
    // The approval the user last switched an optional permission in, and the ones that are off.
    private var switched: (item: DeskItem.ID, off: Set<ModulePermission>)?
    // The form of the channel picker that shows, and the newest load of its list, so a load that
    // an older one overtook keeps nothing.
    private var picked: ChannelForm?
    @ObservationIgnored private var loads = 0

    // style gives the panel style at the Interface scale and reads observed values, so the body
    // follows its changes. chooseFolder asks the user for the folder a Discuss session starts in,
    // and home is the home folder, which the panel shows as "~". channels is where the channel
    // picker gets Slack's channels. clock times how long an approval or a picker has shown.
    package init(
        desk: HeimdallDesk, style: @escaping @MainActor () -> PanelStyle,
        chooseFolder: @escaping @MainActor () async -> URL?, home: String,
        channels: ChannelPickerLinks = .none, clock: any Clock<Duration> = ContinuousClock(),
        pasteboard: NSPasteboard = .general
    ) {
        self.desk = desk
        self.style = style
        self.chooseFolder = chooseFolder
        self.home = home
        picker = channels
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
        picked = nil
        switched = nil
        desk.panelClosed()
    }

    // MARK: Approvals

    // Answers the approval the user clicked on, once it has shown for settle, with its switches as
    // they are.
    package func answer(_ allow: Bool, item: DeskItem.ID) {
        guard hasSettled(item), case .approval(let approval)? = kind(of: item) else { return }
        desk.answer(allow, choice: approval.choice(off: off(item, approval)), item: item)
    }

    // The optional permissions whose switches show off in the approval, to begin with the ones the
    // user has turned off before.
    package func switchedOff(item: DeskItem.ID) -> Set<ModulePermission> {
        guard case .approval(let approval)? = kind(of: item) else { return [] }
        return approval.shownOff(off(item, approval))
    }

    // An optional permission's switch. It only says what Allow would give, so nothing changes
    // until the user presses that.
    package func setPermission(_ permission: ModulePermission, on: Bool, item: DeskItem.ID) {
        guard case .approval(let approval)? = kind(of: item),
            approval.switches.contains(permission)
        else { return }
        var off = off(item, approval)
        if on { off.remove(permission) } else { off.insert(permission) }
        switched = (item, off)
    }

    private func off(_ item: DeskItem.ID, _ approval: ApprovalRequest) -> Set<ModulePermission> {
        if let switched, switched.item == item { return switched.off }
        return approval.refused
    }

    // MARK: Links

    // Open link with true or Cancel with false in a link confirm, or OK in a refused link's
    // notice, once it has shown for settle, so the second click of a double-click can't open a
    // link whose confirm comes up under it.
    package func answerLink(_ open: Bool, item: DeskItem.ID) {
        guard hasSettled(item) else { return }
        desk.answerLink(open, item: item)
    }

    // MARK: Clear offers

    // Clear data with true or Keep with false in an offer to clear a module's data, once it has
    // shown for settle, so the second click of a double-click can't clear the data of a module
    // whose offer comes up under it.
    package func answerClear(_ clear: Bool, item: DeskItem.ID) {
        guard hasSettled(item) else { return }
        desk.answerClear(clear, item: item)
    }

    // MARK: Channel pickers

    // The picker's form, which starts loading with nothing ticked.
    package func channelForm(for item: DeskItem.ID) -> ChannelForm {
        if let picked, picked.item == item { return picked }
        return ChannelForm(item: item)
    }

    // Whether Slack's connected, which the picker reads as it draws.
    var slackConnected: Bool { picker.connected() }

    // Loads Slack's list as the picker shows, and again for Try again or once Slack connects.
    // While Slack isn't connected it asks Slack nothing and offers Settings, and Slack saying
    // it isn't connected, or has signed Bifrost out, does the same. Anything else Slack answers
    // offers Try again. The list comes sorted by name, each channel once.
    //
    // A list from another workspace than the last one starts the ticks again, from what the module
    // reads there, as the user can disconnect and connect to another while the picker's up and a
    // tick is only for the workspace it was made in. The same workspace's list leaves them be.
    package func loadChannels(item: DeskItem.ID) async {
        guard let module = pick(item)?.module else { return }
        loads += 1
        let load = loads
        guard picker.connected() else {
            editPick(item) { $0.list = .notConnected }
            return
        }
        editPick(item) { $0.list = .loading }
        let result = await picker.channels(module)
        guard load == loads, pick(item) != nil else { return }
        editPick(item) { form in
            switch result {
            case .success(let choices):
                if form.tickedIn != choices.workspace.id { form.ticked = choices.chosen }
                form.tickedIn = choices.workspace.id
                var ids: Set<String> = []
                let sorted = choices.channels.filter { ids.insert($0.id).inserted }
                    .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                form.list = .loaded(
                    ChannelChoices(
                        workspace: choices.workspace, channels: sorted, chosen: choices.chosen))
            case .failure(.notConnected), .failure(.needsConnect):
                form.list = .notConnected
            case .failure:
                form.list = .failed
            }
        }
    }

    // The lines the list shows for the search: first every channel the module reads, or the user
    // has ticked, that Slack's list doesn't have, under its id, so it can still be unticked, then
    // each channel whose name holds the search, ignoring case. A name shows cleaned and on one
    // line, with # in front.
    package func channelRows(item: DeskItem.ID) -> [ChannelRow] {
        let form = channelForm(for: item)
        guard case .loaded(let choices) = form.list else { return [] }
        let search = Self.searchTerm(form.search)
        let ticked = Set(form.ticked)
        let known = Set(choices.channels.map(\.id))
        let kept = choices.chosen + form.ticked.filter { !choices.chosen.contains($0) }
        let gone = kept.filter { !known.contains($0) && Self.holds($0, search) }
            .map { ChannelRow(id: $0, label: "#\($0)", ticked: ticked.contains($0)) }
        let found = choices.channels.compactMap { channel -> ChannelRow? in
            let name = cleanText(channel.name)
            guard Self.holds(name, search) else { return nil }
            return ChannelRow(
                id: channel.id, label: "#\(name)", ticked: ticked.contains(channel.id))
        }
        return gone + found
    }

    // Ticks the channel, or unticks it, as long as it's one the list shows or the module
    // already reads. Nothing past the twentieth can be ticked.
    package func toggle(_ channel: String, item: DeskItem.ID) {
        let form = channelForm(for: item)
        guard pick(item) != nil, case .loaded(let choices) = form.list else { return }
        if form.ticked.contains(channel) {
            editPick(item) { $0.ticked.removeAll { $0 == channel } }
        } else if form.ticked.count < ModuleRecord.mostChannels,
            choices.chosen.contains(channel)
                || choices.channels.contains(where: { $0.id == channel })
        {
            editPick(item) { $0.ticked.append(channel) }
        }
    }

    // True while there's room to tick another channel.
    package func canTickMore(item: DeskItem.ID) -> Bool {
        channelForm(for: item).ticked.count < ModuleRecord.mostChannels
    }

    // The search as the user typed or pasted it, on one line and without the characters that
    // show nothing, cut to the longest name a channel can have.
    package func setSearch(_ text: String, item: DeskItem.ID) {
        guard pick(item) != nil else { return }
        editPick(item) { $0.search = String(cleanText(text).prefix(SlackChannel.nameUnits)) }
    }

    // Save needs Slack's list, so the user has seen what they're saving.
    package func canSave(item: DeskItem.ID) -> Bool {
        guard pick(item) != nil, case .loaded = channelForm(for: item).list else { return false }
        return true
    }

    // Save hands the desk the channels ticked and the workspace they're in, once the picker has
    // shown for settle, as Allow waits, so the second click of a double-click on Allow can't save
    // the picker under it.
    package func savePick(item: DeskItem.ID) {
        let form = channelForm(for: item)
        guard hasSettled(item), canSave(item: item), case .loaded(let choices) = form.list
        else { return }
        picked = nil
        desk.answerPick(
            PickedChannels(workspace: choices.workspace.id, channels: form.ticked), item: item)
    }

    // Cancel keeps the channels the module had, once the picker has shown for settle.
    package func cancelPick(item: DeskItem.ID) {
        guard hasSettled(item), pick(item) != nil else { return }
        picked = nil
        desk.answerPick(nil, item: item)
    }

    // Shows Settings > Modules, where Slack connects. The picker stays, and loads its list once
    // Slack's connected.
    package func openSettings() {
        picker.openSettings()
    }

    #if DEBUG
    // True while a channel picker shows with Slack's list loaded, for the test port.
    package var channelsLoaded: Bool {
        guard let current = desk.current, case .channels = current.kind,
            case .loaded = channelForm(for: current.id).list
        else { return false }
        return true
    }

    // The channel picker that shows, with Slack's list by id and name and the channels ticked,
    // for the test port's ticks. nil while no picker shows or its list hasn't loaded.
    package var pickerForTest:
        (item: DeskItem.ID, channels: [(id: String, name: String)], ticked: [String])?
    {
        guard let current = desk.current, case .channels = current.kind else { return nil }
        let form = channelForm(for: current.id)
        guard case .loaded(let choices) = form.list else { return nil }
        return (current.id, choices.channels.map { ($0.id, $0.name) }, form.ticked)
    }
    #endif

    // The search the list filters by, without the spaces round it or a # in front.
    private static func searchTerm(_ search: String) -> String {
        let trimmed = search.trimmed()
        return trimmed.hasPrefix("#") ? String(trimmed.dropFirst()).trimmed() : trimmed
    }

    private static func holds(_ name: String, _ search: String) -> Bool {
        search.isEmpty || name.range(of: search, options: .caseInsensitive) != nil
    }

    private func pick(_ item: DeskItem.ID) -> ChannelPick? {
        guard case .channels(let pick)? = kind(of: item) else { return nil }
        return pick
    }

    private func editPick(_ item: DeskItem.ID, _ change: (inout ChannelForm) -> Void) {
        var changed = channelForm(for: item)
        change(&changed)
        picked = changed
    }

    // True once the item has shown for settle.
    private func hasSettled(_ item: DeskItem.ID) -> Bool {
        guard let seen, seen.item == item else { return false }
        return timeline.now() - seen.at >= Self.settle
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
