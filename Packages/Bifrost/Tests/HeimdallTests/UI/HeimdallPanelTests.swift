import AppKit
import BifrostLayout
import BifrostLook
import BifrostModuleHostCore
import BifrostSessions
import BifrostTestSupport
import Foundation
import SwiftUI
import Testing

@testable import Heimdall

// Heimdall's panel on a real desk whose session start is a fake: it only records the spec it's
// given, so nothing here starts a session. The folder check refuses anything under a Modules
// folder, the folder picker hands back whatever the test sets, and a manual clock times how long
// an approval has shown. The views are drawn through
// the blocks' fixture, which turns accessibility on. It can't see inside a ScrollView, so the
// tests draw the part above the buttons on its own when they read it, and the whole panel when
// they press its buttons. The release notes box is a ScrollView of its own, so its text is read
// on its own too, and ImageRenderer draws nothing inside a ScrollView, so the box's clip is
// measured on its frame around the bare text.

@MainActor
private func panelStyle() -> PanelStyle {
    PanelStyle(
        metrics: CanvasMetrics(interfaceScale: 100), transparency: ThemeTokens.defaultTransparency)
}

private let home = "/Users/test"

private func folder(_ path: String) -> URL {
    URL(filePath: path, directoryHint: .isDirectory)
}

@MainActor
private final class PanelRig {
    let clock = ManualClock()
    let pasteboard = NSPasteboard(name: NSPasteboard.Name("bifrost-heimdall-\(UUID().uuidString)"))
    // What the folder picker gives next.
    var chosen: URL? = folder("/Users/test/work")
    // The short id the fake start reports as launched, or nil for a start refused before it
    // launches, and what it gives back at its end.
    var launch: String? = "abcd1234"
    var result: Result<String, ActionRefusal> = .success("row-1")
    // When set, the start waits here after its folder check, as the real start runs claude.
    var gate: TestGate?
    // When set, the folder picker waits here, as the user takes their time choosing.
    var pickGate: TestGate?
    private(set) var specs: [NewSessionSpec] = []
    private(set) var recorded: [String] = []
    private(set) var desk: HeimdallDesk!
    private(set) var panels: HeimdallPanels!

    init() {
        desk = HeimdallDesk(
            limits: .standard, clock: clock, roots: { [] },
            startSession: { [unowned self] spec, launched in
                self.specs.append(spec)
                await self.gate?.pass()
                if let launch = self.launch { launched(launch) }
                return self.result
            },
            recordSession: { [unowned self] in self.recorded.append($0) },
            open: {},
            // Closing Heimdall's panel releases its body, as the canvas does.
            close: { [unowned self] in self.panels.releaseBody(for: .heimdall) },
            refusesFolder: { folder, _ in
                folder.path(percentEncoded: false).contains("/Modules/")
            })
        panels = HeimdallPanels(
            desk: desk, style: { panelStyle() },
            chooseFolder: { [unowned self] in
                await self.pickGate?.pass()
                return self.chosen
            },
            home: home, clock: clock, pasteboard: pasteboard)
    }

    func end() { pasteboard.releaseGlobally() }

    // Asks in a task of its own, as a Load does, and comes back once the approval is on the desk.
    func ask(_ request: ApprovalRequest) async -> Task<Bool, Never> {
        let desk = desk!
        let held = desk.held
        let task = Task { await desk.ask(request) }
        await waitUntil { desk.held == held + 1 }
        return task
    }

    // Puts a module's Discuss request on the desk and gives the item that shows it.
    func discuss(_ module: String = "ideas", name: String = "Ideas") throws -> DeskItem.ID {
        let request = DiscussRequest.parse(
            title: .string("Flaky login tests"), cards: .array(cards), limits: .standard)
        let ask = DiscussAsk(
            module: module, moduleName: name, source: "/Users/test/code/\(module)-module/dist",
            request: try #require(request))
        guard case .success = desk.discuss(ask) else { throw Refused() }
        return try #require(desk.current?.id)
    }

    // The Discuss request that shows, as the module sent it.
    var ask: DiscussAsk? {
        guard case .discuss(let ask)? = desk.current?.kind else { return nil }
        return ask
    }

    struct Refused: Error {}
}

// How many pixels of the view have any ink, in its own frame and in a band under it, drawn at one
// pixel a point with nothing behind it.
@MainActor
private func ink(of content: some View, band: Int = 80) throws -> (inside: Int, below: Int) {
    let view = VStack(spacing: 0) {
        content
        Color.clear.frame(height: CGFloat(band))
    }
    .frame(width: 300)
    let renderer = ImageRenderer(content: view)
    renderer.scale = 1
    let image = try #require(renderer.cgImage)
    let pixels = Snapshot.pixels(image)
    var inside = 0
    var below = 0
    for y in 0..<image.height {
        for x in 0..<image.width where pixels[(y * image.width + x) * 4 + 3] > 0 {
            if y < image.height - band { inside += 1 } else { below += 1 }
        }
    }
    return (inside, below)
}

private let ideaText = "The login tests fail about one run in ten, always on the same step."
private let notesText =
    "Seen on runs 4809 and 4812.\n\tBoth time out at \"Log in with SSO\" after 30 s."

private let cards: [WireValue] = [
    .object(["label": .string("The idea"), "text": .string(ideaText)]),
    .object(["label": .string("Notes"), "text": .string(notesText)]),
]

private let reasons: [ModulePermission: String] = [
    .notify: "Reminds you about ideas you saved but haven't looked at for a week.",
    .readSessions: "Links each idea to the session you were working in when you saved it.",
    .jobs: "Sorts your saved ideas into themes and writes a one-line summary of each.",
    .discuss: "Lets you start a session about an idea, with its notes ready to copy.",
]

// The Ideas module's approval, asking for these permissions in this order.
private func ideas(
    _ kind: ApprovalRequest.Kind = .load,
    asks: [ModulePermission] = [.notify, .readSessions, .jobs],
    new: Set<ModulePermission>? = nil, module: String = "ideas", name: String = "Ideas",
    source: String = "/Users/test/code/ideas-module/dist/"
) -> ApprovalRequest {
    ApprovalRequest(
        module: module, name: name, source: source, tier: .standard,
        permissions: asks.map { PermissionRequest(permission: $0, reason: reasons[$0] ?? "") },
        new: new ?? Set(asks), kind: kind)
}

private let repo = "github.com/example-owner/ideas-module"

// The Ideas module's install, from a GitHub release unless it's given a folder. Every permission
// is new to the desk, as the user hasn't answered any of them yet.
private func installing(
    asks: [ModulePermission] = [.notify, .readSessions, .jobs], source: String = repo,
    version: String = "1.2.0"
) -> ApprovalRequest {
    var approval = ideas(.install, asks: asks, source: source)
    approval.version = version
    return approval
}

private let releaseNotes =
    "Fixes the due date on notes made after midnight.\nNotes now sort by the date you last "
    + "changed them."

// The Ideas module's update from 1.2.0 to 1.3.0, with the release's notes, and new holding the
// permissions the user hasn't answered.
private func updating(
    asks: [ModulePermission] = [.notify, .readSessions], new: Set<ModulePermission> = [],
    notes: String = releaseNotes, from: String = "1.2.0", to: String = "1.3.0"
) -> ApprovalRequest {
    var approval = ideas(.update, asks: asks, new: new, source: repo)
    approval.version = to
    approval.fromVersion = from
    approval.notes = notes
    return approval
}

// The panel's Return key, as the window gets it.
@MainActor
private func returnKey(in window: NSWindow) throws -> NSEvent {
    try #require(
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
}

private extension ShownBlocks {
    func count(_ text: String) -> Int { elements.filter { $0.shows(text) }.count }

    // The button with the label, if it's there and on.
    func enabled(_ label: String) -> Bool? {
        guard let element = element(label) else { return nil }
        return element.object.isAccessibilityEnabled?()
    }
}

@MainActor
@Suite("Heimdall's panel", .serialized, .testTimeLimit, .tags(.window))
struct HeimdallPanelTests {
    // The approval shows the heading with the tier, the module's id and folder, the Load intro,
    // each permission with the author's reason in quotes, and the never list, with nothing marked
    // New at a Load.
    @Test func theApprovalShowsTierPermissionsReasonsAndTheNeverList() async throws {
        let rig = PanelRig()
        defer { rig.end() }
        let approval = ideas()
        let asked = await rig.ask(approval)
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(
            ApprovalDetails(
                approval: approval, source: rig.panels.shown(folder: approval.source),
                style: panelStyle()))
        await shown.render { shown.element("Allow Ideas?") != nil }
        #expect(shown.element("Standard") != nil)
        #expect(shown.element("ideas \u{00B7} ~/code/ideas-module/dist") != nil)
        #expect(
            shown.element(
                "It asks for these permissions. You can remove any of them later in Settings > "
                    + "Modules.") != nil)
        for permission in [ModulePermission.notify, .readSessions, .jobs] {
            #expect(shown.element(permission.title) != nil)
            #expect(shown.element("\"\(reasons[permission] ?? "")\"") != nil)
        }
        #expect(shown.element(ModulePermission.discuss.title) == nil)
        #expect(shown.element("What a module can never do") != nil)
        expectEqual(
            ApprovalView.never,
            [
                "Access secrets: tokens, logins, keys, .env files, session transcripts, terminal "
                    + "output or the clipboard.",
                "Access the network or local files directly.",
                "Start, read, type into or change a session.",
                "Change Bifrost's settings, skills, hooks or repo trust.",
                "Give itself additional permissions.",
            ])
        for line in ApprovalView.never { #expect(shown.element(line) != nil) }
        #expect(shown.element("New") == nil)
        expectEqual(
            ApprovalView.rows(approval).map(\.title),
            approval.permissions.map(\.permission.title))
        rig.desk.answer(false, item: try #require(rig.desk.current?.id))
        await expectEqual(ended(asked), false)
    }

    // A permission the module works without is marked Optional, and one this Bifrost doesn't know
    // has no row, as there's nothing to allow.
    @Test func anOptionalPermissionIsMarked() throws {
        let entries = [
            PermissionCase.entry("notify", PermissionCase.optional),
            PermissionCase.entry("read-usage"), laterEntry(optional: true),
        ]
        let manifest = try ModuleManifest.parse(moduleBytes(entries: entries).manifest).get()
        let approval = ApprovalRequest(
            module: "demo", name: "Demo", source: "/Users/test/code/demo", tier: manifest.tier,
            permissions: manifest.permissions, new: [.notify, .readUsage], kind: .load)
        let rows = ApprovalView.rows(approval)
        expectEqual(rows.map(\.title), [ModulePermission.notify, .readUsage].map(\.title))
        expectEqual(rows.map(\.optional), [true, false])
        expectEqual(ApprovalView.optionalMark, "Optional")
    }

    // A Reload lists everything the new version asks for, with the new permissions first and
    // marked New, under its own intro. A switch turned back on in Settings marks its permission
    // the same way, with an intro of its own.
    @Test func aReloadMarksOnlyTheNewPermissions() async throws {
        let reload = ideas(
            .reload, asks: [.notify, .readSessions, .jobs, .discuss], new: [.discuss])
        expectEqual(
            ApprovalView.rows(reload).map(\.title),
            [ModulePermission.discuss, .notify, .readSessions, .jobs].map(\.title))
        expectEqual(ApprovalView.rows(reload).map(\.new), [true, false, false, false])
        expectEqual(
            ApprovalView.intro(reload),
            "Ideas now asks for more. The new permissions are marked.")
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(ApprovalDetails(approval: reload, source: "~/code/ideas", style: panelStyle()))
        await shown.render { shown.element("New") != nil }
        expectEqual(shown.count("New"), 1)
        #expect(shown.element(ApprovalView.intro(reload)) != nil)
        #expect(shown.element("\"\(reasons[.discuss] ?? "")\"") != nil)

        let switched = ideas(.switchedOn, new: [.readSessions])
        expectEqual(ApprovalView.rows(switched).map(\.new), [true, false, false])
        expectEqual(ApprovalView.rows(switched).first?.title, ModulePermission.readSessions.title)
        expectEqual(ApprovalView.intro(switched), ApprovalView.switchedOnIntro)
        expectEqual(ApprovalView.intro(ideas()), ApprovalView.loadIntro)
        #expect(ApprovalView.intro(switched) != ApprovalView.intro(reload))

        // An install names its version and its source as the heading shows it, and says when
        // it asks for nothing, and an update names the version it replaces.
        var install = ideas(.install)
        install.version = "1.2.0"
        expectEqual(
            ApprovalView.intro(install, source: "~/code/ideas"),
            "Version 1.2.0 from ~/code/ideas. It asks for these permissions, and you can "
                + "remove any of them later in Settings > Modules.")
        var bare = ideas(.install, asks: [])
        bare.version = "0.4.0"
        expectEqual(
            ApprovalView.intro(bare),
            "Version 0.4.0 from /Users/test/code/ideas-module/dist/. It asks for no "
                + "permissions.")
        var update = ideas(.update, new: [])
        update.fromVersion = "1.2.0"
        expectEqual(
            ApprovalView.intro(update), "You're on 1.2.0. Here's what the release says is new:")
    }

    // An install asks to install the module by its name, with the module's id and repo under the
    // heading, then names the version and where it comes from and lists every permission with
    // the never list. Nothing's marked New, as it's all new, even though the desk counts every
    // permission as unanswered. A folder install names the folder as the heading shows it.
    @Test func anInstallShowsSourceVersionAndPermissions() async throws {
        let rig = PanelRig()
        defer { rig.end() }
        let approval = installing()
        expectEqual(approval.new, [.notify, .readSessions, .jobs])
        let asked = await rig.ask(approval)
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(
            ApprovalDetails(
                approval: approval, source: rig.panels.shown(folder: approval.source),
                style: panelStyle()))
        await shown.render { shown.element("Install Ideas?") != nil }
        #expect(shown.element("Standard") != nil)
        #expect(shown.element("ideas \u{00B7} github.com/example-owner/ideas-module") != nil)
        #expect(
            shown.element(
                "Version 1.2.0 from github.com/example-owner/ideas-module. It asks for these "
                    + "permissions, and you can remove any of them later in Settings > Modules.")
                != nil)
        for permission in [ModulePermission.notify, .readSessions, .jobs] {
            #expect(shown.element(permission.title) != nil)
            #expect(shown.element("\"\(reasons[permission] ?? "")\"") != nil)
        }
        #expect(shown.element(ApprovalView.neverHeading) != nil)
        #expect(shown.element("New") == nil)
        #expect(ApprovalView.rows(approval).allSatisfy { !$0.new })
        expectEqual(
            ApprovalView.rows(approval).map(\.title),
            [ModulePermission.notify, .readSessions, .jobs].map(\.title))

        let folder = installing(source: "/Users/test/code/ideas-module/")
        expectEqual(
            ApprovalView.intro(folder, source: rig.panels.shown(folder: folder.source)),
            "Version 1.2.0 from ~/code/ideas-module. It asks for these permissions, and "
                + "you can remove any of them later in Settings > Modules.")
        rig.desk.answer(false, item: try #require(rig.desk.current?.id))
        await expectEqual(ended(asked), false)
    }

    // slack-read says what comes after the Allow, which depends on whether Slack's connected,
    // and open-links which links open straight away, each in Bifrost's own line under the
    // author's reason. A module that asks for either is Permissive.
    @Test func theSlackAndLinkNotesShowUnderTheirPermissions() async throws {
        func reader(connected: Bool, hosts: [String]) -> ApprovalRequest {
            ApprovalRequest(
                module: "finder", name: "Finder", source: "/Users/test/code/finder",
                tier: .permissive,
                permissions: [
                    PermissionRequest(
                        permission: .slackRead, reason: "Shows the newest messages."),
                    PermissionRequest(
                        permission: .openLinks, reason: "Opens the pages a message links to.",
                        hosts: hosts),
                ], new: [.slackRead, .openLinks], kind: .load, slackConnected: connected)
        }
        let connected = reader(connected: true, hosts: ["example.com", "*.example.org"])
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(
            ApprovalDetails(approval: connected, source: "~/code/finder", style: panelStyle()))
        await shown.render { shown.element("Allow Finder?") != nil }
        #expect(shown.element("Permissive") != nil)
        #expect(shown.element(ModulePermission.slackRead.title) != nil)
        #expect(shown.element("\"Shows the newest messages.\"") != nil)
        #expect(shown.element("You'll choose the channels next.") != nil)
        #expect(
            shown.element(
                "Links to example.com and *.example.org open straight away, and any other link "
                    + "asks you first. *.example.org includes any subdomain of example.org. "
                    + PermissionNotes.bestEffort)
                != nil)
        #expect(shown.element(PermissionNotes.connectFirst) == nil)

        let notConnected = reader(connected: false, hosts: [])
        let other = ShownBlocks([])
        defer { other.close() }
        other.show(
            ApprovalDetails(approval: notConnected, source: "~/code/finder", style: panelStyle()))
        await other.render { other.element("Allow Finder?") != nil }
        #expect(
            other.element("Connect Slack in Settings > Modules, then choose the channels.") != nil)
        #expect(other.element("Every link asks you first.") != nil)
        #expect(other.element(PermissionNotes.chooseNext) == nil)
        // The Standard ones carry none, apart from llm-jobs when the approval has its terms.
        #expect(ApprovalView.rows(ideas()).allSatisfy { $0.note == nil })
    }

    // An install asking for no permissions still goes on the desk, so the user sees the name,
    // version and source before anything of it runs, and says it asks for none, with no
    // permission list and no never list.
    @Test func anInstallAskingNothingSaysSo() async throws {
        let rig = PanelRig()
        defer { rig.end() }
        let approval = installing(
            asks: [], source: "/Users/test/code/tasks-module", version: "0.4.0")
        let asked = await rig.ask(approval)
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(
            ApprovalDetails(
                approval: approval, source: rig.panels.shown(folder: approval.source),
                style: panelStyle()))
        await shown.render { shown.element("Install Ideas?") != nil }
        #expect(
            shown.element("Version 0.4.0 from ~/code/tasks-module. It asks for no permissions.")
                != nil)
        #expect(ApprovalView.listed(approval).isEmpty)
        #expect(shown.element(ApprovalView.neverHeading) == nil)
        for permission in ModulePermission.allCases {
            #expect(shown.element(permission.title) == nil)
        }
        rig.desk.answer(false, item: try #require(rig.desk.current?.id))
        await expectEqual(ended(asked), false)
    }

    // An update names the version it puts in and the one the user's on, shows the release's
    // notes in their box, then says the module asks for more and lists every permission with
    // the new ones first and marked, and the never list.
    @Test func anUpdateShowsBothVersionsNotesAndNewPermissions() async throws {
        let rig = PanelRig()
        defer { rig.end() }
        let notes = "Adds a weekly summary you can send to a session."
        let approval = updating(
            asks: [.notify, .readSessions, .discuss], new: [.discuss], notes: notes, from: "2.0.1",
            to: "2.1.0")
        let asked = await rig.ask(approval)
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(
            ApprovalDetails(
                approval: approval, source: rig.panels.shown(folder: approval.source),
                style: panelStyle()))
        await shown.render { shown.element("Update Ideas to 2.1.0?") != nil }
        #expect(shown.element("ideas \u{00B7} github.com/example-owner/ideas-module") != nil)
        #expect(shown.element("You're on 2.0.1. Here's what the release says is new:") != nil)
        expectEqual(ApprovalView.notes(approval), notes)
        #expect(shown.view(NSScrollView.self) != nil)
        #expect(shown.element(ApprovalView.noNotes) == nil)
        #expect(
            shown.element("Ideas now asks for more. The new permissions are marked.") != nil)
        #expect(shown.element(ApprovalView.nothingNew) == nil)
        expectEqual(shown.count("New"), 1)
        expectEqual(
            ApprovalView.rows(approval).map(\.title),
            [ModulePermission.discuss, .notify, .readSessions].map(\.title))
        expectEqual(ApprovalView.rows(approval).map(\.new), [true, false, false])
        for permission in [ModulePermission.notify, .readSessions, .discuss] {
            #expect(shown.element(permission.title) != nil)
        }
        #expect(shown.element(ApprovalView.neverHeading) != nil)
        rig.desk.answer(false, item: try #require(rig.desk.current?.id))
        await expectEqual(ended(asked), false)
    }

    // Every update asks, even one that asks for nothing new, and shows its notes and says it
    // asks for nothing new, with no permission list and no never list. A release with no notes,
    // or only blank lines, says so in place of the box.
    @Test func anUpdateWithNothingNewSaysSo() async throws {
        let rig = PanelRig()
        defer { rig.end() }
        let approval = updating()
        let asked = await rig.ask(approval)
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(
            ApprovalDetails(
                approval: approval, source: rig.panels.shown(folder: approval.source),
                style: panelStyle()))
        await shown.render { shown.element(ApprovalView.nothingNew) != nil }
        #expect(shown.element("Update Ideas to 1.3.0?") != nil)
        #expect(shown.element("You're on 1.2.0. Here's what the release says is new:") != nil)
        expectEqual(ApprovalView.notes(approval), releaseNotes)
        #expect(shown.view(NSScrollView.self) != nil)
        #expect(shown.element(ApprovalView.noNotes) == nil)
        #expect(shown.element(ApprovalView.more("Ideas")) == nil)
        #expect(shown.element("New") == nil)
        #expect(ApprovalView.listed(approval).isEmpty)
        #expect(shown.element(ApprovalView.neverHeading) == nil)
        for permission in ModulePermission.allCases {
            #expect(shown.element(permission.title) == nil)
        }
        rig.desk.answer(false, item: try #require(rig.desk.current?.id))
        await expectEqual(ended(asked), false)

        for notes in ["", " \n\t\n"] {
            let bare = updating(notes: notes)
            #expect(ApprovalView.notes(bare) == nil)
            let plain = ShownBlocks([])
            defer { plain.close() }
            plain.show(ApprovalDetails(approval: bare, source: repo, style: panelStyle()))
            await plain.render { plain.element(ApprovalView.noNotes) != nil }
            #expect(plain.element(ApprovalView.nothingNew) != nil)
            #expect(plain.view(NSScrollView.self) == nil)
        }
    }

    // Release notes are the author's own words, so they show as plain text: a markdown link
    // shows as the characters it's written with, and nothing in them is a link. Combining marks
    // hang below their letter and pass cleanText, and the box clips them to its frame. The box
    // keeps its height whatever the notes hold, and a long body scrolls inside it.
    @Test func notesArePlainAndClipped() async throws {
        let style = panelStyle()
        let link = "See [the docs](https://e.example) for more."
        expectEqual(ApprovalView.notes(updating(notes: link)), link)
        let text = ShownBlocks([])
        defer { text.close() }
        text.show(ReleaseNotesText(notes: link, style: style))
        await text.render { text.element(link) != nil }
        #expect(text.element("See the docs for more.") == nil)
        #expect(!text.elements.contains { $0.role == .link })

        // Four letters with 40 marks under each.
        let marks = String(repeating: "a" + String(repeating: "\u{0316}", count: 40), count: 4)
        let loose = try ink(of: ReleaseNotesText(notes: marks, style: style).font(style.font))
        #expect(loose.inside > 0 && loose.below > 0)
        let boxed = try ink(
            of: ReleaseNotesText(notes: marks, style: style)
                .modifier(ReleaseNotesFrame(style: style)).font(style.font))
        #expect(boxed.inside > 0)
        expectEqual(boxed.below, 0)

        let long = (1...30).map { "Line \($0) of the notes." }.joined(separator: "\n")
        for (notes, scrolls) in [(long, true), ("One line.", false)] {
            let box = ShownBlocks([])
            defer { box.close() }
            box.show(
                ReleaseNotesBox(notes: notes, style: style)
                    .frame(width: 300)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading))
            await box.render { (box.view(NSScrollView.self)?.documentView?.frame.height ?? 0) > 0 }
            let scroll = try #require(box.view(NSScrollView.self))
            let document = try #require(scroll.documentView)
            expectEqual(scroll.frame.height, style.points(ReleaseNotesBox.height))
            expectEqual((document.frame.height > scroll.frame.height), scrolls, "\(scrolls)")
        }
    }

    // An install's buttons are Don't install and Install, and an update's Not now and Update,
    // in place of Don't allow and Allow, and each answers the desk the same way.
    @Test func theButtonsFollowTheKind() async throws {
        #expect(ApprovalView.install == "Install" && ApprovalView.dontInstall == "Don't install")
        #expect(ApprovalView.update == "Update" && ApprovalView.notNow == "Not now")
        let rig = PanelRig()
        defer { rig.end() }
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(HeimdallPanelView(panels: rig.panels, style: { panelStyle() }))
        let allow = [ApprovalView.dontAllow, ApprovalView.allow]
        let install = [ApprovalView.dontInstall, ApprovalView.install]
        let update = [ApprovalView.notNow, ApprovalView.update]
        let cases: [(ApprovalRequest, buttons: [String], others: [String], press: String)] = [
            (installing(), install, allow + update, ApprovalView.install),
            (installing(), install, allow + update, ApprovalView.dontInstall),
            (updating(), update, allow + install, ApprovalView.update),
            (updating(), update, allow + install, ApprovalView.notNow),
            (ideas(), allow, install + update, ApprovalView.allow),
        ]
        for (approval, buttons, others, press) in cases {
            let asked = await rig.ask(approval)
            let item = try #require(rig.desk.current?.id)
            await shown.render { shown.element(press) != nil && rig.panels.seenItem == item }
            for label in buttons { #expect(shown.element(label) != nil, "\(label)") }
            for label in others { #expect(shown.element(label) == nil, "\(label)") }
            rig.clock.advance(by: HeimdallPanels.settle)
            #expect(try #require(shown.element(press)).press())
            await expectEqual(ended(asked), (press == buttons[1]), "\(press)")
            #expect(rig.desk.current == nil)
        }
    }

    // Allow and Don't allow answer the approval they were drawn for once it has shown for half a
    // second, and a late click for an approval that's gone never lands on the next one.
    @Test func allowAndDontAllowAnswerTheDesk() async throws {
        let rig = PanelRig()
        defer { rig.end() }
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(HeimdallPanelView(panels: rig.panels, style: { panelStyle() }))
        let refused = await rig.ask(ideas())
        let refusedItem = try #require(rig.desk.current?.id)
        await shown.render {
            shown.element(ApprovalView.dontAllow) != nil && rig.panels.seenItem == refusedItem
        }
        rig.clock.advance(by: HeimdallPanels.settle)
        #expect(try #require(shown.element(ApprovalView.dontAllow)).press())
        await expectEqual(ended(refused), false)
        await shown.render { shown.element(HeimdallPanelView.empty) != nil }

        let first = await rig.ask(ideas())
        let second = await rig.ask(ideas(module: "notes", name: "Notes"))
        let firstItem = try #require(rig.desk.current?.id)
        await shown.render {
            shown.element(ApprovalView.allow) != nil && rig.panels.seenItem == firstItem
        }
        rig.clock.advance(by: HeimdallPanels.settle)
        #expect(try #require(shown.element(ApprovalView.allow)).press())
        #expect(await ended(first))
        let secondItem = try #require(rig.desk.current?.id)
        #expect(secondItem != firstItem)
        rig.clock.advance(by: HeimdallPanels.settle)
        rig.panels.answer(true, item: firstItem)
        expectEqual(rig.desk.current?.id, secondItem)
        await shown.render { rig.panels.seenItem == secondItem }
        rig.clock.advance(by: HeimdallPanels.settle)
        rig.panels.answer(false, item: secondItem)
        await expectEqual(ended(second), false)
        #expect(rig.desk.current == nil)
    }

    // The second click of a double-click on Allow lands on the approval that comes up under it,
    // and it's ignored until that approval has shown for half a second.
    @Test func aDoubleClickNeverAnswersTheNextApproval() async throws {
        let rig = PanelRig()
        defer { rig.end() }
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(HeimdallPanelView(panels: rig.panels, style: { panelStyle() }))
        let first = await rig.ask(ideas())
        let second = await rig.ask(ideas(module: "notes", name: "Notes"))
        let firstItem = try #require(rig.desk.current?.id)
        await shown.render {
            shown.element(ApprovalView.allow) != nil && rig.panels.seenItem == firstItem
        }
        // A press as it first shows does nothing.
        #expect(try #require(shown.element(ApprovalView.allow)).press())
        expectEqual(rig.desk.current?.id, firstItem)
        rig.clock.advance(by: .milliseconds(499))
        rig.panels.answer(true, item: firstItem)
        expectEqual(rig.desk.current?.id, firstItem)
        rig.clock.advance(by: .milliseconds(1))
        #expect(try #require(shown.element(ApprovalView.allow)).press())
        #expect(await ended(first))
        let secondItem = try #require(rig.desk.current?.id)
        await shown.render { rig.panels.seenItem == secondItem }
        #expect(try #require(shown.element(ApprovalView.allow)).press())
        expectEqual(rig.desk.current?.id, secondItem)
        rig.clock.advance(by: HeimdallPanels.settle)
        #expect(try #require(shown.element(ApprovalView.allow)).press())
        #expect(await ended(second))
    }

    // The request shows the module's name in the heading, then its caption, title and cards in
    // one box, the prompt with its placeholder, and the folder with nothing chosen yet.
    @Test func theDiscussViewShowsTitleAndCards() async throws {
        let rig = PanelRig()
        defer { rig.end() }
        let item = try rig.discuss()
        let ask = try #require(rig.ask)
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(DiscussDetails(panels: rig.panels, item: item, ask: ask, style: panelStyle()))
        await shown.render { shown.element("Ideas suggests a session") != nil }
        #expect(shown.element("ideas \u{00B7} ~/code/ideas-module/dist") != nil)
        for text in [
            "From the module. These aren't sent with your prompt, so copy what you need.",
            "Flaky login tests", "The idea", ideaText, "Notes", notesText, "Your prompt",
            "Only what you write here goes to the session.", "Folder", "Choose\u{2026}",
            "No folder chosen",
        ] {
            #expect(shown.element(text) != nil, "\(text)")
        }
        expectEqual(shown.count("Copy"), 2)
        expectEqual(ask.request.cards.map(\.text), [ideaText, notesText])
    }

    // Copy puts the card's text on the pasteboard exactly as the module gave it, LF and tab
    // included, and that card's button reads Copied.
    @Test func copyPutsTheCardTextOnThePasteboard() async throws {
        let rig = PanelRig()
        defer { rig.end() }
        let item = try rig.discuss()
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(
            DiscussDetails(
                panels: rig.panels, item: item, ask: try #require(rig.ask), style: panelStyle()))
        await shown.render { shown.count("Copy") == 2 }
        #expect(try #require(shown.element("Copy")).press())
        await shown.render { shown.element("Copied") != nil }
        let copied = try #require(rig.panels.form(for: item).copied)
        expectEqual(rig.pasteboard.string(forType: .string), [ideaText, notesText][copied])
        rig.panels.copy(card: 1, item: item)
        expectEqual(rig.pasteboard.string(forType: .string), notesText)
        expectEqual(rig.panels.form(for: item).copied, 1)
        await shown.render { shown.count("Copy") == 1 && shown.count("Copied") == 1 }
        // A copy for an item that's gone puts nothing there.
        rig.pasteboard.clearContents()
        rig.panels.copy(card: 0, item: item + 1)
        #expect(rig.pasteboard.string(forType: .string) == nil)
    }

    // Nothing the user gave one request carries over to the next.
    @Test func eachRequestStartsWithAnEmptyPrompt() async throws {
        let rig = PanelRig()
        defer { rig.end() }
        let first = try rig.discuss()
        rig.panels.setPrompt("Find out why", item: first)
        await rig.panels.choose(item: first)
        rig.panels.copy(card: 0, item: first)
        expectEqual(rig.panels.form(for: first).prompt, "Find out why")
        #expect(rig.panels.form(for: first).folder != nil)
        rig.panels.cancel(item: first)
        #expect(rig.desk.current == nil)

        let second = try rig.discuss("notes", name: "Notes")
        #expect(second != first)
        expectEqual(rig.panels.form(for: second), DiscussForm(item: second))
        // A late edit for the first request doesn't reach the second.
        rig.panels.setPrompt("Old words", item: first)
        #expect(rig.panels.form(for: second).prompt.isEmpty)
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(
            DiscussDetails(
                panels: rig.panels, item: second, ask: try #require(rig.ask), style: panelStyle()))
        await shown.render { shown.element("Notes suggests a session") != nil }
        #expect(shown.element("Only what you write here goes to the session.") != nil)
        #expect(shown.element("No folder chosen") != nil)
    }

    // What the user pastes into the prompt loses the characters that show nothing or turn text
    // around, so the field shows what the session gets. Tab and LF stay.
    @Test func aPasteLosesItsHiddenCharacters() async throws {
        let rig = PanelRig()
        defer { rig.end() }
        let item = try rig.discuss()
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(
            DiscussDetails(
                panels: rig.panels, item: item, ask: try #require(rig.ask), style: panelStyle()))
        await shown.render { shown.view(NSTextView.self) != nil }
        let editor = try #require(shown.view(NSTextView.self))
        let board = NSPasteboard(name: NSPasteboard.Name("bifrost-paste-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("Look\u{200B} at\u{202E} this\n\tplease\u{2066}", forType: .string)
        #expect(editor.readSelection(from: board, type: .string))
        let clean = "Look at this\n\tplease"
        await shown.render { rig.panels.form(for: item).prompt == clean }
        await shown.render { editor.string == clean }
    }

    // Start session stays off until there's a prompt with something in it and a folder, then
    // starts the session in that folder with only the user's prompt.
    @Test func startNeedsAPromptAndAFolder() async throws {
        let rig = PanelRig()
        defer { rig.end() }
        let item = try rig.discuss()
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(HeimdallPanelView(panels: rig.panels, style: { panelStyle() }))
        await shown.render { shown.element(DiscussView.start) != nil }
        expectEqual(shown.enabled(DiscussView.start), false)
        #expect(!rig.panels.canStart(item: item))

        rig.panels.setPrompt(" \n\u{200B}", item: item)
        #expect(!rig.panels.canStart(item: item))
        rig.chosen = nil
        await rig.panels.choose(item: item)
        rig.panels.setPrompt("Find out why the login tests time out", item: item)
        #expect(!rig.panels.canStart(item: item))
        rig.chosen = folder("/Users/test/work")
        await rig.panels.choose(item: item)
        #expect(rig.panels.canStart(item: item))
        await shown.render { shown.enabled(DiscussView.start) == true }

        #expect(try #require(shown.element(DiscussView.start)).press())
        await shown.render { rig.desk.current == nil }
        expectEqual(rig.specs.count, 1)
        let spec = try #require(rig.specs.first)
        expectEqual(spec.prompt, "Find out why the login tests time out")
        expectEqual(spec.cwd, "/Users/test/work")
        expectEqual(spec.name, "Ideas: Find out why the login tests time out")
        expectEqual(rig.recorded, ["abcd1234"])
    }

    // A folder that holds module data puts the refusal under the folder and starts nothing, and
    // the line stays until another folder is chosen. A start refused before it launched says why
    // in the same place and leaves the request open.
    @Test func aRefusedFolderShowsItsLine() async throws {
        let rig = PanelRig()
        defer { rig.end() }
        let item = try rig.discuss()
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(
            DiscussDetails(
                panels: rig.panels, item: item, ask: try #require(rig.ask), style: panelStyle()))
        rig.panels.setPrompt("Find out why", item: item)
        rig.chosen = folder(
            "/Users/test/Library/Application Support/Bifrost Dev/Modules/data/ideas")
        await rig.panels.choose(item: item)
        await rig.panels.start(item: item)
        #expect(rig.specs.isEmpty)
        expectEqual(rig.desk.current?.id, item)
        expectEqual(rig.panels.form(for: item).problem, DiscussRules.folderRefusal)
        await shown.render { shown.element(DiscussRules.folderRefusal) != nil }
        #expect(
            shown.element("~/Library/Application Support/Bifrost Dev/Modules/data/ideas") != nil)

        rig.chosen = folder("/Users/test/work")
        await rig.panels.choose(item: item)
        #expect(rig.panels.form(for: item).problem == nil)
        await shown.render { shown.element(DiscussRules.folderRefusal) == nil }
        #expect(shown.element("~/work") != nil)

        rig.launch = nil
        rig.result = .failure(.dirMissing)
        await rig.panels.start(item: item)
        expectEqual(rig.desk.current?.id, item)
        expectEqual(rig.panels.form(for: item).problem, ActionRefusal.dirMissing.message)
        expectEqual(rig.panels.form(for: item).prompt, "Find out why")
        await shown.render { shown.element(ActionRefusal.dirMissing.message) != nil }
    }

    // While a start is under way every control is off and a spinner shows, and a close of the
    // panel meanwhile doesn't stop the start.
    @Test func aStartUnderWayTurnsTheButtonsOff() async throws {
        let rig = PanelRig()
        defer { rig.end() }
        let gate = TestGate()
        defer { gate.openAll() }
        rig.gate = gate
        let item = try rig.discuss()
        rig.panels.setPrompt("Find out why", item: item)
        await rig.panels.choose(item: item)
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(HeimdallPanelView(panels: rig.panels, style: { panelStyle() }))
        await shown.render { shown.enabled(DiscussView.start) == true }

        let start = Task { await rig.panels.start(item: item) }
        #expect(await gate.waitUntilHolding())
        #expect(rig.panels.form(for: item).starting)
        #expect(!rig.panels.canStart(item: item))
        await shown.render {
            shown.enabled(DiscussView.start) == false && shown.enabled(DiscussView.cancel) == false
        }
        rig.panels.setPrompt("Something else", item: item)
        rig.panels.cancel(item: item)
        expectEqual(rig.desk.current?.id, item)
        expectEqual(rig.panels.form(for: item).prompt, "Find out why")

        _ = rig.panels.body(for: .heimdall)
        rig.panels.releaseBody(for: .heimdall)
        #expect(rig.desk.current == nil)
        gate.open()
        await ended(start)
        expectEqual(rig.specs.count, 1)
        expectEqual(rig.recorded, ["abcd1234"])
    }

    // With nothing on the desk the panel says so. Its body is made once until it's released, and
    // releasing it is what tells the desk the panel closed, which answers No to an approval.
    @Test func theEmptyPanelSaysSo() async throws {
        let rig = PanelRig()
        defer { rig.end() }
        expectEqual(HeimdallPanelView.empty, "Nothing's waiting for you here.")
        #expect(rig.panels.body(for: .settings) == nil)
        let body = try #require(rig.panels.body(for: .heimdall))
        #expect(rig.panels.body(for: .heimdall) === body)
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(HeimdallPanelView(panels: rig.panels, style: { panelStyle() }))
        await shown.render { shown.element(HeimdallPanelView.empty) != nil }
        #expect(shown.element(ApprovalView.allow) == nil)

        let asked = await rig.ask(ideas())
        await shown.render { shown.element(HeimdallPanelView.empty) == nil }
        rig.panels.releaseBody(for: .heimdall)
        await expectEqual(ended(asked), false)
        #expect(rig.desk.current == nil)
        await shown.render { shown.element(HeimdallPanelView.empty) != nil }
        #expect(rig.panels.body(for: .heimdall) !== body)
    }

    // Combining marks hang below their letter, so a reason made of them would paint over the next
    // permission. A plain Text lets them, but the approval clips the reason to its own frame, so
    // nothing shows below its row. A Reload's intro holds the module's name, and a name made of
    // marks stays inside the intro the same way.
    @Test func moduleTextStaysInsideItsRow() throws {
        // Four letters with 40 marks under each, far more than the manifest takes, so the clip
        // is the second guard.
        let marks = String(repeating: "a" + String(repeating: "\u{0316}", count: 40), count: 4)
        let style = panelStyle()
        let loose = try ink(of: Text(verbatim: marks).font(style.font))
        #expect(loose.inside > 0 && loose.below > 0)
        let row = ApprovalRow(
            title: ModulePermission.notify.title, reason: "\"\(marks)\"", new: false)
        let line = try ink(of: PermissionLine(row: row, style: style).font(style.font))
        #expect(line.inside > 0)
        expectEqual(line.below, 0)

        // One letter with 39 marks under it, a name of 40 units.
        let name = "a" + String(repeating: "\u{0316}", count: 39)
        let reload = ideas(.reload, new: [.notify], name: name)
        let looseIntro = try ink(of: Text(verbatim: ApprovalView.intro(reload)).font(style.font))
        #expect(looseIntro.below > 0)
        let intro = try ink(of: ApprovalIntro(approval: reload).font(style.font))
        #expect(intro.inside > 0)
        expectEqual(intro.below, 0)
        // An update that asks for more says so in a line holding the name, clipped the same way.
        let more = try ink(of: ModuleLine(text: ApprovalView.more(name)).font(style.font))
        #expect(more.inside > 0)
        expectEqual(more.below, 0)
    }

    // Allow isn't the default button, so Return answers nothing, even once the approval has shown
    // long enough for a click to count.
    @Test func returnNeverAllows() async throws {
        let rig = PanelRig()
        defer { rig.end() }
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(HeimdallPanelView(panels: rig.panels, style: { panelStyle() }))
        let asked = await rig.ask(ideas())
        let item = try #require(rig.desk.current?.id)
        await shown.render {
            shown.element(ApprovalView.allow) != nil && rig.panels.seenItem == item
        }
        rig.clock.advance(by: HeimdallPanels.settle)
        _ = shown.window.performKeyEquivalent(with: try returnKey(in: shown.window))
        await shown.render { true }
        expectEqual(rig.desk.current?.id, item)
        rig.desk.answer(false, item: item)
        await expectEqual(ended(asked), false)
    }

    // Install and Update aren't the default button either, so Return installs and updates
    // nothing.
    @Test func returnNeverInstalls() async throws {
        let rig = PanelRig()
        defer { rig.end() }
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(HeimdallPanelView(panels: rig.panels, style: { panelStyle() }))
        for (approval, yes) in [
            (installing(), ApprovalView.install), (updating(), ApprovalView.update),
        ] {
            let asked = await rig.ask(approval)
            let item = try #require(rig.desk.current?.id)
            await shown.render { shown.element(yes) != nil && rig.panels.seenItem == item }
            rig.clock.advance(by: HeimdallPanels.settle)
            _ = shown.window.performKeyEquivalent(with: try returnKey(in: shown.window))
            await shown.render { true }
            expectEqual(rig.desk.current?.id, item, "\(yes)")
            rig.desk.answer(false, item: item)
            await expectEqual(ended(asked), false)
        }
    }

    // A folder shows with the home folder as "~" and without the characters that show nothing or
    // turn the rest of the line around.
    @Test func hiddenCharactersLeaveTheShownFolder() async throws {
        let rig = PanelRig()
        defer { rig.end() }
        let tricky = "/Users/test/code/evil\u{202E}txt.app\u{200B}/"
        expectEqual(rig.panels.shown(folder: tricky), "~/code/eviltxt.app")
        expectEqual(rig.panels.shown(folder: "/Users/test"), "~")
        expectEqual(rig.panels.shown(folder: "/Users/tester/code"), "/Users/tester/code")
        let approval = ApprovalRequest(
            module: "ideas", name: "Ideas", source: tricky, tier: .standard,
            permissions: [PermissionRequest(permission: .notify, reason: "To say it's done.")],
            new: [.notify], kind: .load)
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(
            ApprovalDetails(
                approval: approval, source: rig.panels.shown(folder: approval.source),
                style: panelStyle()))
        await shown.render { shown.element("ideas \u{00B7} ~/code/eviltxt.app") != nil }
        #expect(
            !shown.elements.contains {
                (($0.label ?? "") + ($0.value ?? "")).unicodeScalars.contains("\u{202E}")
            })
    }

    // A folder the picker hands back once a start is under way changes nothing, so the session
    // starts in the folder the user had when they pressed Start session.
    @Test func aFolderPickedDuringAStartIsIgnored() async throws {
        let rig = PanelRig()
        defer { rig.end() }
        let gate = TestGate()
        defer { gate.openAll() }
        let pick = TestGate()
        defer { pick.openAll() }
        let item = try rig.discuss()
        rig.panels.setPrompt("Find out why", item: item)
        await rig.panels.choose(item: item)
        rig.pickGate = pick
        let choosing = Task { await rig.panels.choose(item: item) }
        #expect(await pick.waitUntilHolding())
        rig.gate = gate
        let start = Task { await rig.panels.start(item: item) }
        #expect(await gate.waitUntilHolding())
        rig.chosen = folder("/Users/test/other")
        pick.open()
        await ended(choosing)
        expectEqual(rig.panels.form(for: item).folder, folder("/Users/test/work"))
        gate.open()
        await ended(start)
        expectEqual(rig.specs.map(\.cwd), ["/Users/test/work"])
    }

    // MARK: Links

    // The confirm shows the module's name, the whole URL as one text that wraps rather than
    // being cut, however long, and the host it goes to under it, with the module's id and where
    // it came from under the heading.
    @Test func theConfirmShowsTheWholeURL() async throws {
        let rig = PanelRig()
        defer { rig.end() }
        let path = (0..<60).map { "part\($0)" }.joined(separator: "/")
        let long = try #require(LinkRule.web("https://docs.example.org/\(path)?q=1#top"))
        let ask = LinkAsk(
            module: "ideas", moduleName: "Ideas", source: "/Users/test/code/ideas-module/dist",
            url: long)
        #expect(rig.desk.confirmLink(ask) { _ in })
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(
            LinkConfirmDetails(
                ask: ask, source: rig.panels.shown(folder: ask.source), style: panelStyle()))
        await shown.render { shown.element("Open this link?") != nil }
        #expect(shown.element("ideas \u{00B7} ~/code/ideas-module/dist") != nil)
        #expect(shown.element("Ideas wants to open this link in your browser.") != nil)
        #expect(shown.element(long.absoluteString) != nil)
        #expect(shown.element("It goes to docs.example.org.") != nil)

        // At the panel's width the long link takes many lines, where a short one takes one.
        func height(_ url: URL) -> Double {
            let details = LinkConfirmDetails(
                ask: LinkAsk(module: "ideas", moduleName: "Ideas", source: "~", url: url),
                source: "~", style: panelStyle())
            return NSHostingView(rootView: details.frame(width: 300)).fittingSize.height
        }
        let short = try #require(LinkRule.web("https://docs.example.org/"))
        #expect(height(long) > height(short) + 100)
    }

    // A refused link's notice says why, under the module's name, and OK closes it once it has
    // shown long enough for a click to count.
    @Test func aRefusedLinkSaysWhy() async throws {
        let rig = PanelRig()
        defer { rig.end() }
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(HeimdallPanelView(panels: rig.panels, style: { panelStyle() }))
        #expect(rig.desk.refuseLink(moduleName: "Ideas"))
        let item = try #require(rig.desk.current?.id)
        await shown.render {
            shown.element(LinkRefusedView.ok) != nil && rig.panels.seenItem == item
        }
        let details = ShownBlocks([])
        defer { details.close() }
        details.show(LinkRefusedDetails(moduleName: "Ideas", style: panelStyle()))
        await details.render { details.element("Bifrost didn't open this link") != nil }
        #expect(
            details.element(
                "It holds something that looks like a token or key, so it stays on your "
                    + "Mac.") != nil)
        #expect(details.element("Ideas") != nil)
        #expect(try #require(shown.element(LinkRefusedView.ok)).press())
        expectEqual(rig.desk.current?.id, item)
        rig.clock.advance(by: HeimdallPanels.settle)
        #expect(try #require(shown.element(LinkRefusedView.ok)).press())
        #expect(rig.desk.current == nil)
    }

    // Cancel opens nothing and Open link opens the link, each once the confirm has shown long
    // enough for a click to count, so the second click of a double-click opens nothing. Open
    // link isn't the default button, so Return opens nothing either.
    @Test func openLinkAndCancelAnswerTheDesk() async throws {
        let rig = PanelRig()
        defer { rig.end() }
        let opened = Recorder<URL>()
        let link = try #require(LinkRule.web("https://example.com/a"))
        let ask = LinkAsk(module: "ideas", moduleName: "Ideas", source: "/tmp/ideas", url: link)
        let shown = ShownBlocks([])
        defer { shown.close() }
        shown.show(HeimdallPanelView(panels: rig.panels, style: { panelStyle() }))
        #expect(rig.desk.confirmLink(ask) { opened.record($0.url) })
        let first = try #require(rig.desk.current?.id)
        await shown.render {
            shown.element(LinkConfirmView.cancel) != nil && rig.panels.seenItem == first
        }
        #expect(try #require(shown.element(LinkConfirmView.open)).press())
        expectEqual(rig.desk.current?.id, first)
        rig.clock.advance(by: HeimdallPanels.settle)
        _ = shown.window.performKeyEquivalent(with: try returnKey(in: shown.window))
        await shown.render { true }
        expectEqual(rig.desk.current?.id, first)
        #expect(try #require(shown.element(LinkConfirmView.cancel)).press())
        #expect(rig.desk.current == nil)
        #expect(opened.values.isEmpty)

        #expect(rig.desk.confirmLink(ask) { opened.record($0.url) })
        let second = try #require(rig.desk.current?.id)
        await shown.render {
            shown.element(LinkConfirmView.open) != nil && rig.panels.seenItem == second
        }
        rig.clock.advance(by: HeimdallPanels.settle)
        #expect(try #require(shown.element(LinkConfirmView.open)).press())
        expectEqual(opened.values, [link])
        #expect(rig.desk.current == nil)
    }
}
