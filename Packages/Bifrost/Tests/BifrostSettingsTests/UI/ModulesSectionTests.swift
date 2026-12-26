import AppKit
import BifrostFoundation
import BifrostLook
import BifrostSessions
import BifrostTestSupport
import Foundation
import Observation
import SwiftUI
import Testing

@testable import BifrostSettings

// Settings > Modules (docs/behaviour/settings.md, "Settings > Modules"): the later text in a build
// with no module host, and what a Bifrost Dev build made without it or a Release app missing its
// bundled one says instead, the installed modules with their installs, updates and Go back, the
// Developer mode check box, Load from folder… with its refusal, the list of loaded modules with
// their tiers, sample data switches, permissions and module jobs, and the search. The module
// system is a fake set of links, so no test opens a folder picker or the install dialog, reads a
// folder, reaches GitHub or starts a host. The section shows in a window that's never ordered
// front, and the tests read it through its accessibility elements, which SwiftUI only builds while
// accessibility is on in the environment.

// Every row's label in the order of the page.
private let everyRow = [
    "Slack", "Installed modules", "Daily jobs for all modules", "Developer mode",
]

// A change the section asked the module system for: the module's id and the value it set.
private struct Change<Value: Equatable>: Equatable {
    let module: String
    let value: Value
}

// A permission switch the section turned.
private struct Switched: Equatable {
    let module: String
    let permission: String
    let on: Bool
}

// The module system as the section sees it, with each action recorded.
@MainActor
@Observable
private final class FakeModules {
    var available = true
    var hostProblem: String?
    var rows: [DevModuleRow] = []
    // How the next Load from folder… ends.
    var loadAnswer = ModuleLoad.loaded
    var loads = 0
    var opened: [String] = []
    var reloaded: [String] = []
    var removed: [String] = []
    var folderChecks = 0
    var switched: [Switched] = []
    var models: [Change<ModelChoice>] = []
    var caps: [Change<Int>] = []
    // How many jobs every module has started today and the cap on them, and each cap for all
    // modules the section set.
    var jobsInAll = (used: 0, cap: 200)
    var capsInAll: [Int?] = []
    var capInAllUnsaved = false
    var canSave = true
    var installed: [InstalledModuleRow] = []
    // How the next Install from folder… and Install from GitHub… end.
    var folderAnswer = ModuleLoad.loaded
    var gitHubAnswer = ModuleLoad.loaded
    var folderInstalls = 0
    var gitHubInstalls = 0
    var updated: [String] = []
    var wentBack: [String] = []
    // What the next Go back gives: why it was refused, or nil.
    var goBackAnswer: String?
    var checks = 0
    var samples: [Change<Bool>] = []
    // The modules whose Choose channels… was pressed.
    var chosen: [String] = []
    // Holds an update or the check for updates until the test opens it.
    var updateGate: TestGate?
    var checkGate: TestGate?

    var links: ModulesLinks {
        ModulesLinks(
            available: { self.available }, hostProblem: { self.hostProblem },
            rows: { self.rows },
            load: {
                self.loads += 1
                return self.loadAnswer
            }, open: { self.opened.append($0) },
            reload: {
                self.reloaded.append($0)
                return nil
            }, remove: { self.removed.append($0) }, checkFolders: { self.folderChecks += 1 },
            setPermission: { self.switched.append(Switched(module: $0, permission: $1, on: $2)) },
            setModel: { self.models.append(Change(module: $0, value: $1)) },
            setDailyCap: { self.caps.append(Change(module: $0, value: $1)) },
            setDailyCapInAll: { self.capsInAll.append($0) }, jobsInAll: { self.jobsInAll },
            capInAllUnsaved: { self.capInAllUnsaved }, canSave: { self.canSave },
            installed: { self.installed },
            installFromFolder: {
                self.folderInstalls += 1
                return self.folderAnswer
            },
            installFromGitHub: {
                self.gitHubInstalls += 1
                return self.gitHubAnswer
            },
            update: {
                self.updated.append($0)
                await self.updateGate?.pass()
                return nil
            },
            goBack: {
                self.wentBack.append($0)
                return self.goBackAnswer
            },
            checkForUpdates: {
                self.checks += 1
                await self.checkGate?.pass()
            },
            setSampleData: { self.samples.append(Change(module: $0, value: $1)) },
            chooseChannels: { self.chosen.append($0) })
    }
}

private let ideas = DevModuleRow(id: "ideas", name: "Ideas", folder: "~/code/ideas-module/dist")
private let standup = DevModuleRow(
    id: "standup-board", name: "Standup board", folder: "~/code/standup-board/dist",
    problem: "Bifrost couldn't find this module's folder.")
private let noManifest = "That folder has no bifrost-module.json."

// The permissions and module jobs of the mockup's Ideas, with the titles Heimdall gives them.
private let notifyPermission = ModulePermissionRow(
    id: "notify", title: "Show notifications",
    reason: "Reminds you about ideas you saved but haven't looked at for a week.", on: true)
private let sessionsPermission = ModulePermissionRow(
    id: "read-sessions", title: "See your session list: names, states, folders and branches",
    reason: "Links each idea to the session you were working in when you saved it.", on: false)
private let jobsPermission = ModulePermissionRow(
    id: "llm-jobs",
    title: "Send text to an AI model for short jobs. It can't use the web, files or tools.",
    reason: "Sorts your saved ideas into themes and writes a one-line summary of each.", on: true)
private let ideasAsking = DevModuleRow(
    id: "ideas", name: "Ideas", folder: "~/code/ideas-module/dist",
    permissions: [notifyPermission, sessionsPermission, jobsPermission],
    jobs: ModuleJobsRow(model: .standard, cap: 50, usedToday: 3))
// A module that asks only for notifications, so it has no module jobs.
private let reminders = DevModuleRow(
    id: "reminders", name: "Reminders", folder: "~/code/reminders",
    permissions: [notifyPermission])
// A module that asks for nothing.
private let quiet = DevModuleRow(
    id: "standup-board", name: "Standup board", folder: "~/code/standup-board/dist")

// The installed modules of the mockup: Notes from a repo, Tasks from a folder.
private let notes = InstalledModuleRow(
    id: "notes", name: "Notes", version: "1.2.0", source: "owner-a/notes-module")
private let tasks = InstalledModuleRow(
    id: "tasks", name: "Tasks", version: "0.4.0", source: "~/code/tasks-module",
    update: .upToDate)
private let offline = "Bifrost couldn't reach GitHub. Check your connection and try again."
private let taken = "A module with the id notes is already installed."

// A reason as its row shows it, in quotes.
private func quoted(_ reason: String) -> String { "\"\(reason)\"" }

// One accessibility element under the section: its label and its value.
@MainActor
private struct Element {
    let object: AnyObject
    let role: NSAccessibility.Role?
    let label: String?
    let value: String?
    // A check box's value: 1 while it's on, 0 while it's off.
    let number: Int?

    func shows(_ text: String) -> Bool { label == text || value == text }

    func press() -> Bool { object.accessibilityPerformPress?() ?? false }
}

// The section in a window that's never ordered front.
@MainActor
private final class ShownModules {
    let window: NSWindow
    let host: NSView

    init(_ model: SettingsModel) {
        UITestApp.prepare()
        let frame = NSRect(x: 0, y: 0, width: 720, height: 600)
        window = NSWindow(
            contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSView(frame: frame)
        let host = NSHostingView(
            rootView: SettingsPageContent(model: model, page: .modules)
                .environment(\.accessibilityEnabled, true))
        host.frame = frame
        window.contentView?.addSubview(host)
        self.host = host
    }

    var elements: [Element] {
        var found: [Element] = []
        var next: [AnyObject] = [host]
        while let item = next.popLast() {
            let value: Any? = item.accessibilityValue?() ?? nil
            found.append(
                Element(
                    object: item, role: item.accessibilityRole?() ?? nil,
                    label: item.accessibilityLabel?() ?? nil, value: value as? String,
                    number: (value as? NSNumber)?.intValue))
            let children = (item.accessibilityChildren?() ?? nil) ?? []
            next += children.map { $0 as AnyObject }
        }
        return found
    }

    func element(_ text: String) -> Element? {
        elements.first { $0.shows(text) }
    }

    func count(_ text: String) -> Int {
        elements.filter { $0.shows(text) }.count
    }

    func shows(_ text: String) -> Bool { element(text) != nil }

    // The button or the check box with the label, not the text that shows the same words.
    func button(_ label: String) -> Element? {
        elements.first { $0.role == .button && $0.label == label }
    }

    func checkBox(_ label: String) -> Element? {
        elements.first { $0.role == .checkBox && $0.label == label }
    }

    // The model the Model menu shows as chosen, as accessibility reads it. It's the only menu
    // here, and SwiftUI gives a menu's label in a form that accessibilityLabel() doesn't read.
    func chosenModel() -> String? {
        elements.first { $0.role == .menuButton }?.value
    }

    // The AppKit text field with the accessibility label.
    func field(_ label: String) -> NSTextField? {
        var next: [NSView] = [host]
        while let view = next.popLast() {
            if let field = view as? NSTextField, field.accessibilityLabel() == label {
                return field
            }
            next += view.subviews
        }
        return nil
    }

    // Types the text into the field and ends the edit, as the field's delegate hears it.
    func type(_ text: String, into field: NSTextField) {
        field.stringValue = text
        field.delegate?.controlTextDidChange?(
            Notification(name: NSControl.textDidChangeNotification, object: field))
        field.delegate?.controlTextDidEndEditing?(
            Notification(name: NSControl.textDidEndEditingNotification, object: field))
    }

    // Lays the section out until the condition holds, for at most the usual wait limit.
    @discardableResult
    func wait(
        sourceLocation: SourceLocation = #_sourceLocation, until condition: () -> Bool
    ) async -> Bool {
        await render(host, sourceLocation: sourceLocation, until: condition)
    }

    func close() { window.close() }
}

@MainActor
@Suite("Settings > Modules", .serialized, .testTimeLimit, .tags(.window))
struct ModulesSectionTests {
    // A build with no module host has no Modules page, even with Developer mode on in the file, and
    // nothing of it is drawn or found.
    @Test func withNoHostThereIsNoPage() async throws {
        let p = try await SettingsParts()
        try await p.store.edit { $0.developerMode = true }
        #expect(!ModulesSection(model: p.model).available)
        #expect(!p.model.has(.modules))
        let shown = ShownModules(p.model)
        defer { shown.close() }
        shown.host.layoutSubtreeIfNeeded()
        #expect(!shown.shows("Developer mode"))
        #expect(!shown.shows(ModulesRows.loadButton))
        for query in ["developer", "modules", "install"] {
            p.model.navigator.search(query)
            let found = p.model.navigator.results?.contains { $0.target?.page == .modules }
            expectEqual(found, false, "\(query)")
        }
    }

    // Off is the default, and then the check box with its hint is all Developer mode shows, even
    // with modules on the list. The installed modules show above it either way.
    @Test func withDeveloperModeOffOnlyTheSwitchShows() async throws {
        let p = try await SettingsParts()
        let fake = FakeModules()
        fake.rows = [ideas]
        p.model.links = SettingsLinks(confirm: { _ in true }, modules: fake.links)
        let section = ModulesSection(model: p.model)
        #expect(section.available && !section.developerMode)
        #expect(section.moduleRows.isEmpty)
        await expectEqual(shownLabels(SectionRows(model: p.model, section: .modules)), everyRow)
        let shown = ShownModules(p.model)
        defer { shown.close() }
        await shown.wait { shown.shows(ModulesRows.developerModeHint) }
        // The box's On or Off is inside its own element, which takes the row's label.
        #expect(shown.shows("Developer mode"))
        for text in [ModulesRows.loadButton, ModulesRows.emptyList, "Ideas", "Open"] {
            #expect(!shown.shows(text), "\(text)")
        }
        // Load does nothing while Developer mode is off.
        await section.load()
        expectEqual(fake.loads, 0)
    }

    // On, Load from folder… shows under the hint with the empty line, and the loaded modules
    // replace that line, each with its name, id, folder and buttons, and its problem under it.
    // Showing the section looks for each module's folder again.
    @Test func withDeveloperModeOnTheRowsAndLoadShow() async throws {
        let p = try await SettingsParts()
        let fake = FakeModules()
        p.model.links = SettingsLinks(confirm: { _ in true }, modules: fake.links)
        try await p.store.edit { $0.developerMode = true }
        let section = ModulesSection(model: p.model)
        await expectEqual(shownLabels(SectionRows(model: p.model, section: .modules)), everyRow)
        let shown = ShownModules(p.model)
        defer { shown.close() }
        await shown.wait { shown.shows(ModulesRows.emptyList) }
        #expect(section.developerMode)
        #expect(shown.shows(ModulesRows.loadButton))
        // Each showing checks, and shownLabels has shown the section once already.
        await shown.wait { fake.folderChecks >= 1 }
        #expect(!shown.shows("Open"))

        // One row: each of its buttons reaches the links with the module's id.
        fake.rows = [ideas]
        await shown.wait { shown.shows("Open") }
        #expect(!shown.shows(ModulesRows.emptyList))
        for text in ["Ideas", "ideas", "~/code/ideas-module/dist"] {
            #expect(shown.shows(text), "\(text)")
        }
        expectEqual(shown.element("Open")?.press(), true)
        expectEqual(shown.element("Reload")?.press(), true)
        expectEqual(shown.element("Remove")?.press(), true)
        await shown.wait { fake.reloaded == ["ideas"] && fake.removed == ["ideas"] }
        expectEqual(fake.opened, ["ideas"])

        // Two rows, and the second one's problem shows with no close button.
        fake.rows = [ideas, standup]
        await shown.wait { shown.count("Open") == 2 }
        #expect(shown.count("Reload") == 2 && shown.count("Remove") == 2)
        for text in ["Standup board", "standup-board", "~/code/standup-board/dist"] {
            #expect(shown.shows(text), "\(text)")
        }
        #expect(shown.shows("Bifrost couldn't find this module's folder."))
        #expect(!shown.shows("Close"))
        expectEqual(section.moduleRows, [ideas, standup])
    }

    // A refused load shows its reason under the button, with a close button, and the list stays
    // as it was. The reason goes when it's closed, when a later load works, when Developer mode
    // goes off, or when Settings closes, and a cancelled picker leaves it where it is.
    @Test func aLoadRefusalShowsUnderTheButton() async throws {
        let p = try await SettingsParts()
        let fake = FakeModules()
        fake.rows = [ideas]
        p.model.links = SettingsLinks(modules: fake.links)
        try await p.store.edit { $0.developerMode = true }
        let section = ModulesSection(model: p.model)
        let shown = ShownModules(p.model)
        defer { shown.close() }
        await shown.wait { shown.shows(ModulesRows.loadButton) }

        fake.loadAnswer = .refused(noManifest)
        expectEqual(shown.element(ModulesRows.loadButton)?.press(), true)
        await shown.wait { shown.shows(noManifest) }
        expectEqual(fake.loads, 1)
        #expect(shown.shows("Ideas") && !shown.shows(ModulesRows.emptyList))
        expectEqual(shown.element("Close")?.press(), true)
        await shown.wait { !shown.shows(noManifest) }
        #expect(p.model.modules.loadError == nil)

        await section.load()
        await shown.wait { shown.shows(noManifest) }
        fake.loadAnswer = .cancelled
        await section.load()
        expectEqual(p.model.modules.loadError, noManifest)
        #expect(shown.shows(noManifest))
        fake.loadAnswer = .loaded
        await section.load()
        await shown.wait { !shown.shows(noManifest) }
        expectEqual(fake.loads, 4)

        fake.loadAnswer = .refused(noManifest)
        await section.load()
        expectEqual(p.model.modules.loadError, noManifest)
        try await p.store.edit { $0.developerMode = false }
        await waitUntil { p.model.modules.loadError == nil }
        try await p.store.edit { $0.developerMode = true }
        await section.load()
        expectEqual(p.model.modules.loadError, noManifest)
        p.model.windowClosed()
        #expect(p.model.modules.loadError == nil)
    }

    // A folder in the home shows the home as "~". Another folder, or one whose name only starts
    // with the home's, stays as it is.
    @Test func theFolderShowsTheHomeAsATilde() {
        let home = "/Users/someone"
        expectEqual(ModulesRows.shortFolder("/Users/someone/code/x", home: home), "~/code/x")
        expectEqual(ModulesRows.shortFolder("/Users/someone", home: home + "/"), "~")
        expectEqual(ModulesRows.shortFolder("/Users/someone2/x", home: home), "/Users/someone2/x")
        expectEqual(ModulesRows.shortFolder("/opt/modules/x", home: home), "/opt/modules/x")
        expectEqual(ModulesRows.shortFolder("/x", home: "/"), "/x")
    }

    // Each row shows its tier after the id, and its arrow opens the row, with each permission's
    // title and the author's reason under it in quotes, and a second press closes it. A dev
    // module that asks for nothing still has an arrow, for its Use sample data switch, but no
    // Permissions group.
    @Test func aRowShowsItsTierAndPermissionsWithReasons() async throws {
        let p = try await SettingsParts()
        let fake = FakeModules()
        fake.rows = [ideasAsking, quiet]
        p.model.links = SettingsLinks(modules: fake.links)
        try await p.store.edit { $0.developerMode = true }
        let section = ModulesSection(model: p.model)
        let shown = ShownModules(p.model)
        defer { shown.close() }
        await shown.wait { shown.count("Open") == 2 }
        expectEqual(shown.count("Standard"), 2)
        #expect(shown.button("Ideas") != nil)
        #expect(shown.button("Standup board") != nil)
        #expect(!shown.shows(ModulesRows.permissionsHeading))
        #expect(!shown.shows(notifyPermission.title))

        expectEqual(shown.button("Ideas")?.press(), true)
        await shown.wait { shown.shows(ModulesRows.permissionsHeading) }
        #expect(section.isOpen("ideas") && !section.isOpen("standup-board"))
        for permission in ideasAsking.permissions {
            #expect(shown.shows(permission.title), "\(permission.id)")
            #expect(shown.shows(quoted(permission.reason)), "\(permission.id)")
        }
        expectEqual(shown.count(ModulesRows.permissionsHeading), 1)

        expectEqual(shown.button("Ideas")?.press(), true)
        await shown.wait { !shown.shows(ModulesRows.permissionsHeading) }
        #expect(!shown.shows(quoted(notifyPermission.reason)))
        #expect(!section.isOpen("ideas"))
    }

    // A permission's switch asks the module system to turn it the other way, with the module's
    // id and the permission's. The box keeps showing what the module system says until that
    // changes, so a switch turned on shows Off while its approval waits.
    @Test func aSwitchCallsSetPermission() async throws {
        let p = try await SettingsParts()
        let fake = FakeModules()
        fake.rows = [ideasAsking]
        p.model.links = SettingsLinks(modules: fake.links)
        try await p.store.edit { $0.developerMode = true }
        ModulesSection(model: p.model).toggle("ideas")
        let shown = ShownModules(p.model)
        defer { shown.close() }
        await shown.wait { shown.checkBox(sessionsPermission.title) != nil }
        expectEqual(shown.checkBox(notifyPermission.title)?.number, 1)
        expectEqual(shown.checkBox(sessionsPermission.title)?.number, 0)
        expectEqual(shown.checkBox(notifyPermission.title)?.press(), true)
        expectEqual(shown.checkBox(sessionsPermission.title)?.press(), true)
        await shown.wait { fake.switched.count == 2 }
        expectEqual(
            fake.switched,
            [
                Switched(module: "ideas", permission: "notify", on: false),
                Switched(module: "ideas", permission: "read-sessions", on: true),
            ])
        // A change elsewhere in the row shows once the section has drawn the newest rows, and the
        // boxes still read what the module system says.
        var drawn = ideasAsking
        drawn.permissions[2].reason = "Drawn again."
        fake.rows = [drawn]
        await shown.wait { shown.shows(quoted("Drawn again.")) }
        expectEqual(shown.checkBox(notifyPermission.title)?.number, 1)
        expectEqual(shown.checkBox(sessionsPermission.title)?.number, 0)

        var switched = drawn
        switched.permissions[0].on = false
        switched.permissions[1].on = true
        fake.rows = [switched]
        await shown.wait {
            shown.checkBox(notifyPermission.title)?.number == 0
                && shown.checkBox(sessionsPermission.title)?.number == 1
        }
        expectEqual(fake.switched.count, 2)
    }

    // slack-read's row lists its channels under the reason with Choose channels…, which asks the
    // module system to open Heimdall's picker for that module, and open-links' row says which
    // links open straight away, with no button.
    @Test func aSlackRowShowsItsChannelsAndChooseChannels() async throws {
        expectEqual(ModulesRows.channels([]), "No channels chosen yet.")
        expectEqual(
            ModulesRows.channels(["general", "team-chat"]), "Channels: #general, #team-chat")
        expectEqual(ModulesRows.chooseChannels, "Choose channels\u{2026}")
        expectEqual(
            ModulesRows.channelsWaiting,
            "Reconnect the workspace to use the chosen channels.")
        expectEqual(
            ModulesRows.channelsElsewhere,
            "No channels chosen in this workspace. Those from another workspace are kept.")
        let p = try await SettingsParts()
        let fake = FakeModules()
        let slack = ModulePermissionRow(
            id: "slack-read", title: "Read messages in the public Slack channels you choose",
            reason: "Shows the newest messages.", on: true,
            detail: ModulesRows.channels(["C0123ABCD"]), action: ModulesRows.chooseChannels)
        let links = ModulePermissionRow(
            id: "open-links", title: "Open links in your browser",
            reason: "Opens the pages a message links to.", on: true,
            detail: "Every link asks you first.")
        fake.rows = [
            DevModuleRow(
                id: "finder", name: "Finder", folder: "~/code/finder", tier: "Permissive",
                permissions: [slack, links])
        ]
        p.model.links = SettingsLinks(modules: fake.links)
        try await p.store.edit { $0.developerMode = true }
        ModulesSection(model: p.model).toggle("finder")
        let shown = ShownModules(p.model)
        defer { shown.close() }
        await shown.wait { shown.shows("Channels: #C0123ABCD") }
        #expect(shown.shows("Every link asks you first."))
        #expect(shown.shows("Permissive"))
        let choose = shown.elements.filter {
            $0.role == .button && $0.label == ModulesRows.chooseChannels
        }
        expectEqual(choose.count, 1)
        expectEqual(shown.button(ModulesRows.chooseChannels)?.press(), true)
        await shown.wait { fake.chosen == ["finder"] }
        expectEqual(fake.chosen, ["finder"])
        #expect(fake.switched.isEmpty)
    }

    // A switch that can't change, as llm-jobs-auto can't while llm-jobs is off, shows disabled
    // and a press on it asks for nothing.
    @Test func aSwitchThatCantChangeIsDisabled() async throws {
        let p = try await SettingsParts()
        let fake = FakeModules()
        var jobsOff = jobsPermission
        jobsOff.on = false
        let auto = ModulePermissionRow(
            id: "llm-jobs-auto", title: "Run module jobs without waiting for you to press Refresh",
            reason: "Sums up your ideas each morning.", on: false, enabled: false)
        var asking = ideasAsking
        asking.permissions = [jobsOff, auto]
        fake.rows = [asking]
        p.model.links = SettingsLinks(modules: fake.links)
        try await p.store.edit { $0.developerMode = true }
        ModulesSection(model: p.model).toggle("ideas")
        let shown = ShownModules(p.model)
        defer { shown.close() }
        await shown.wait { shown.checkBox(auto.title) != nil }
        let box = try #require(shown.checkBox(auto.title))
        expectEqual(box.object.isAccessibilityEnabled?(), false)
        expectEqual(shown.checkBox(jobsOff.title)?.object.isAccessibilityEnabled?(), true)
        _ = box.press()
        // Once the section has drawn a later change, the press has had its turn.
        var drawn = asking
        drawn.permissions[1].reason = "Drawn again."
        fake.rows = [drawn]
        await shown.wait { shown.shows(quoted("Drawn again.")) }
        #expect(fake.switched.isEmpty)
    }

    // The Module jobs group only shows in the open row of a module that asks for module jobs,
    // under its permissions.
    @Test func theJobsGroupShowsOnlyForAModuleThatAsksForJobs() async throws {
        let p = try await SettingsParts()
        let fake = FakeModules()
        fake.rows = [reminders]
        p.model.links = SettingsLinks(modules: fake.links)
        try await p.store.edit { $0.developerMode = true }
        let section = ModulesSection(model: p.model)
        section.toggle("reminders")
        let shown = ShownModules(p.model)
        defer { shown.close() }
        await shown.wait { shown.shows(quoted(notifyPermission.reason)) }
        #expect(shown.shows(ModulesRows.permissionsHeading))
        for text in [ModulesRows.jobsHeading, ModulesRows.modelLabel, ModulesRows.dailyCapLabel] {
            #expect(!shown.shows(text), "\(text)")
        }

        fake.rows = [reminders, ideasAsking]
        section.toggle("ideas")
        await shown.wait { shown.shows(ModulesRows.jobsHeading) }
        expectEqual(shown.count(ModulesRows.permissionsHeading), 2)
        expectEqual(shown.count(ModulesRows.jobsHeading), 1)
        #expect(shown.shows(ModulesRows.modelLabel) && shown.shows(ModulesRows.dailyCapLabel))

        section.toggle("ideas")
        await shown.wait { !shown.shows(ModulesRows.jobsHeading) }
        expectEqual(shown.count(ModulesRows.permissionsHeading), 1)
    }

    // The model choices are the New session dialog's, the menu shows the module's model, and a
    // choice reaches setModel. The cap field sets a whole number from 1 to 500 when its edit
    // ends. It keeps anything else and says the range, and the cap it already has clears that.
    @Test func theModelAndCapCallTheirLinks() async throws {
        expectEqual(
            ModulesSection.modelChoices.map(\.text),
            ["Default", "Fable", "Opus", "Sonnet", "Haiku"])
        expectEqual(
            ModulesSection.modelChoices.map(\.value),
            [.standard, .fable, .opus, .sonnet, .haiku])
        expectEqual(ModulesSection.dailyCap(" 12 "), 12)
        expectEqual(ModulesSection.dailyCap("1e2"), 100)
        for text in ["0", "501", "-1", "2.5", "ten", ""] {
            #expect(ModulesSection.dailyCap(text) == nil, "\(text)")
        }

        let p = try await SettingsParts()
        let fake = FakeModules()
        fake.rows = [ideasAsking]
        p.model.links = SettingsLinks(modules: fake.links)
        try await p.store.edit { $0.developerMode = true }
        let section = ModulesSection(model: p.model)
        section.toggle("ideas")
        section.setModel("ideas", .opus)
        expectEqual(fake.models, [Change(module: "ideas", value: .opus)])

        let shown = ShownModules(p.model)
        defer { shown.close() }
        await shown.wait { shown.field(ModulesRows.dailyCapLabel) != nil }
        let field = try #require(shown.field(ModulesRows.dailyCapLabel))
        expectEqual(field.stringValue, "50")
        expectEqual(shown.chosenModel(), "Default")
        for text in ["", "0", "501", "-3", "2.5", "ten"] {
            shown.type(text, into: field)
        }
        expectEqual(field.stringValue, "ten")
        let range = SettingsModel.notSaved(NumberRow.notANumber(ModulesRows.dailyCaps))
        await shown.wait { shown.shows(range) }
        shown.type("50", into: field)
        await shown.wait { !shown.shows(range) }
        #expect(fake.caps.isEmpty)
        await shown.wait { field.stringValue == "50" }
        for text in ["120", " 7 ", "1", "500"] {
            shown.type(text, into: field)
        }
        expectEqual(fake.caps, [120, 7, 1, 500].map { Change(module: "ideas", value: $0) })
        await shown.wait { field.stringValue == "50" }

        var opus = ideasAsking
        opus.jobs?.model = .opus
        fake.rows = [opus]
        await shown.wait { shown.chosenModel() == "Opus" }
        expectEqual(fake.models.count, 1)
    }

    // The close didn't know of a refused cap, and folding the module away lost its text.
    @Test func aRefusedCapStopsTheClose() async throws {
        let p = try await SettingsParts()
        let fake = FakeModules()
        fake.rows = [ideasAsking]
        fake.jobsInAll = (used: 3, cap: 200)
        p.model.links = SettingsLinks(modules: fake.links)
        try await p.store.edit { $0.developerMode = true }
        let section = ModulesSection(model: p.model)
        section.toggle("ideas")
        let shown = ShownModules(p.model)
        defer { shown.close() }
        await shown.wait { shown.field(ModulesRows.dailyCapLabel) != nil }
        shown.type("5000", into: try #require(shown.field(ModulesRows.dailyCapLabel)))
        section.toggle("ideas")
        await shown.wait { shown.field(ModulesRows.dailyCapLabel) == nil }
        await expectEqual(p.model.saveAndClose(), false)
        expectEqual(
            p.model.navigator.marked, SettingsTarget(.modules(.developerMode), item: "ideas"))
        await shown.wait { shown.field(ModulesRows.dailyCapLabel)?.stringValue == "5000" }
        #expect(fake.caps.isEmpty)
        shown.type("120", into: try #require(shown.field(ModulesRows.dailyCapLabel)))
        expectEqual(fake.caps, [Change(module: "ideas", value: 120)])

        shown.type("ten", into: try #require(shown.field(ModulesRow.jobsInAll.rawValue)))
        await expectEqual(p.model.saveAndClose(), false)
        expectEqual(p.model.navigator.marked, SettingsTarget(.modules(.jobsInAll)))
        // It asks once, as for any other row.
        #expect(await p.model.saveAndClose())
    }

    // The Module jobs heading reads how many jobs have run today out of the cap, and follows the
    // module system as the count and the cap change.
    @Test func theJobCountReadsUsedOfCap() async throws {
        expectEqual(ModulesRows.jobsToday(used: 3, cap: 50), "3 of 50 today")
        expectEqual(ModulesRows.jobsToday(used: 0, cap: 1), "0 of 1 today")
        let p = try await SettingsParts()
        let fake = FakeModules()
        fake.rows = [ideasAsking]
        p.model.links = SettingsLinks(modules: fake.links)
        try await p.store.edit { $0.developerMode = true }
        ModulesSection(model: p.model).toggle("ideas")
        let shown = ShownModules(p.model)
        defer { shown.close() }
        await shown.wait { shown.shows("3 of 50 today") }
        var later = ideasAsking
        later.jobs = ModuleJobsRow(model: .haiku, cap: 80, usedToday: 4)
        fake.rows = [later]
        await shown.wait { shown.shows("4 of 80 today") }
        #expect(!shown.shows("3 of 50 today"))
        await shown.wait { shown.field(ModulesRows.dailyCapLabel)?.stringValue == "80" }
    }

    // The daily cap for all modules shows under the installed modules whether Developer mode is
    // on or off, with how many jobs every module has started today under it, and follows the
    // module system as both change. Its field sets a whole number from 1 to 1000 when its edit
    // ends. It keeps anything else and says the range, and the cap it already has clears that. The
    // search finds it by its label, and a search for another row's label leaves it out.
    @Test func theSettingsRowShowsUsedOfCap() async throws {
        expectEqual(ModulesRows.jobsInAll(used: 3, cap: 200), "3 of 200 used today")
        // A count past the cap, from a heimdall.json Heimdall couldn't read or a cap lowered after
        // jobs ran, shows as the cap reached rather than a number bigger than the cap.
        expectEqual(ModulesRows.jobsInAll(used: 1_000_000, cap: 200), "200 of 200 used today")
        expectEqual(ModulesRows.jobsInAll(used: 150, cap: 100), "100 of 100 used today")
        expectEqual(ModulesRows.dailyCapsInAll, 1...1000)
        expectEqual(ModulesSection.dailyCapInAll(" 12 "), 12)
        expectEqual(ModulesSection.dailyCapInAll("1000"), 1000)
        for text in ["0", "1001", "-1", "2.5", "ten", ""] {
            #expect(ModulesSection.dailyCapInAll(text) == nil, "\(text)")
        }

        let p = try await SettingsParts()
        let fake = FakeModules()
        fake.jobsInAll = (used: 3, cap: 200)
        p.model.links = SettingsLinks(modules: fake.links)
        let section = ModulesSection(model: p.model)
        #expect(section.jobsInAll == (used: 3, cap: 200))
        let shown = ShownModules(p.model)
        defer { shown.close() }
        await shown.wait { shown.shows("3 of 200 used today") }
        #expect(shown.shows(ModulesRow.jobsInAll.rawValue))
        let field = try #require(shown.field(ModulesRow.jobsInAll.rawValue))
        expectEqual(field.stringValue, "200")
        for text in ["0", "1001", "-3", "2.5", "ten"] {
            shown.type(text, into: field)
        }
        expectEqual(field.stringValue, "ten")
        let range = SettingsModel.notSaved(NumberRow.notANumber(ModulesRows.dailyCapsInAll))
        await shown.wait { shown.shows(range) }
        shown.type("200", into: field)
        await shown.wait { !shown.shows(range) }
        #expect(fake.capsInAll.isEmpty)
        await shown.wait { field.stringValue == "200" }
        for text in ["300", " 7 ", "1", "1000"] {
            shown.type(text, into: field)
        }
        expectEqual(fake.capsInAll, [300, 7, 1, 1000])
        fake.jobsInAll = (used: 4, cap: 300)
        await shown.wait { shown.shows("4 of 300 used today") }
        await shown.wait { field.stringValue == "300" }
        #expect(!shown.shows("3 of 200 used today"))

        try await p.store.edit { $0.developerMode = true }
        await shown.wait { shown.shows(ModulesRows.loadButton) }
        #expect(shown.shows("4 of 300 used today"))
        await expectEqual(shownLabels(SectionRows(model: p.model, section: .modules)), everyRow)
    }

    // While the cap for all modules can't be saved, its row says so under the count, in the words
    // a module's own row uses, and stops once it has saved. When nothing can be saved for as long
    // as Bifrost runs, it doesn't say that Bifrost is still trying.
    @Test func theCapForAllModulesSaysWhenItIsntSaved() async throws {
        let p = try await SettingsParts()
        let fake = FakeModules()
        fake.jobsInAll = (used: 3, cap: 20)
        p.model.links = SettingsLinks(modules: fake.links)
        let shown = ShownModules(p.model)
        defer { shown.close() }
        let warning = "Bifrost couldn't save this change, so it may be undone after a restart. "
            + "Bifrost is still trying."
        await shown.wait { shown.shows("3 of 20 used today") }
        #expect(!shown.shows(warning))
        fake.capInAllUnsaved = true
        await shown.wait { shown.shows(warning) }
        #expect(shown.shows("3 of 20 used today"))
        fake.capInAllUnsaved = false
        await shown.wait { !shown.shows(warning) }
        #expect(shown.shows("3 of 20 used today"))
        fake.capInAllUnsaved = true
        fake.canSave = false
        let section = ModulesSection(model: p.model)
        expectEqual(
            section.capInAllWarning,
            "Bifrost couldn't save this change, so it may be undone after a restart.")
    }

    // A build with no host it can run says why on the page: a Bifrost Dev build made without the
    // host says how to build it, and a Release app missing its bundled one says to download Bifrost
    // again. No row shows, and links that give no reason give no page.
    @Test func withNoHostTheProblemShows() async throws {
        #expect(ModulesLinks.none.hostProblem() == nil)
        let p = try await SettingsParts()
        let fake = FakeModules()
        fake.available = false
        fake.hostProblem = ModulesRows.noHostHint
        p.model.links = SettingsLinks(modules: fake.links)
        try await p.store.edit { $0.developerMode = true }
        #expect(p.model.has(.modules))
        let shown = ShownModules(p.model)
        defer { shown.close() }
        await shown.wait { shown.shows(ModulesRows.noHostHint) }
        #expect(!shown.shows("Developer mode"))
        #expect(!shown.shows(ModulesRows.loadButton))

        fake.hostProblem = ModulesRows.notBundledHint
        await shown.wait { shown.shows(ModulesRows.notBundledHint) }
        expectEqual(
            ModulesRows.notBundledHint,
            "This copy of Bifrost is missing its module host, so download Bifrost again "
                + "to use modules.")
        #expect(!shown.shows(ModulesRows.noHostHint))
        #expect(!shown.shows("Developer mode"))

        fake.hostProblem = nil
        await shown.wait { !shown.shows(ModulesRows.notBundledHint) }
        #expect(!p.model.has(.modules))
    }

    // Combining marks hang below their letter, so a reason, name, id or folder made of them would
    // paint over the next line. A plain Text lets them, even past a line under it, but the switch
    // and the row's info clip each text to its own frame, so nothing shows below them.
    @Test func moduleTextStaysInsideItsRow() throws {
        // Four letters with 40 marks under each, far more than the manifest takes, so the clip
        // is the second guard.
        let marks = String(repeating: "a" + String(repeating: "\u{0316}", count: 40), count: 4)
        let style = PanelStyle(
            metrics: CanvasMetrics(interfaceScale: 100),
            transparency: ThemeTokens.defaultTransparency)
        let loose = try ink(of: Text(verbatim: marks).font(style.font))
        #expect(loose.inside > 0 && loose.below > 0)
        let permission = ModulePermissionRow(
            id: "notify", title: notifyPermission.title, reason: marks, on: true)
        let line = try ink(
            of: PermissionSwitch(permission: permission, style: style) { _ in }.font(style.font))
        #expect(line.inside > 0)
        expectEqual(line.below, 0)

        let overLine = try ink(
            of: VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: marks).lineLimit(1)
                Text(verbatim: "~/code/ideas")
            }
            .font(style.font))
        #expect(overLine.below > 0)
        let rows = [
            DevModuleRow(id: "ideas", name: marks, folder: "~/code/ideas"),
            DevModuleRow(id: marks, name: "Ideas", folder: "~/code/ideas"),
            DevModuleRow(id: "ideas", name: "Ideas", folder: "~/code/" + marks),
        ]
        for (index, row) in rows.enumerated() {
            let info = try ink(of: ModuleInfo(row: row, style: style).font(style.font))
            #expect(info.inside > 0, "row \(index)")
            expectEqual(info.below, 0, "row \(index)")
        }
        // An installed row's name and id come from the manifest and its source from the record,
        // so they're clipped the same way.
        let installed = [
            InstalledModuleRow(id: "notes", name: marks, version: "1.2.0", source: "o/n"),
            InstalledModuleRow(id: marks, name: "Notes", version: "1.2.0", source: "o/n"),
            InstalledModuleRow(id: "notes", name: "Notes", version: "1.2.0", source: marks),
        ]
        for (index, row) in installed.enumerated() {
            let info = try ink(of: ModuleInfo(row: row, style: style).font(style.font))
            #expect(info.inside > 0, "installed row \(index)")
            expectEqual(info.below, 0, "installed row \(index)")
        }
    }

    // F6: a refused load's reason and a module's problem share the error line, which a plain
    // ErrorLineView lets marks paint below, and both clip it to its line.
    @Test func theErrorLinesStayInsideTheirLine() throws {
        let marks = String(repeating: "a" + String(repeating: "\u{0316}", count: 40), count: 4)
        let style = PanelStyle(
            metrics: CanvasMetrics(interfaceScale: 100),
            transparency: ThemeTokens.defaultTransparency)
        let loose = try ink(
            of: ErrorLineView(text: marks, metrics: style.metrics, close: nil).font(style.font))
        #expect(loose.inside > 0 && loose.below > 0)
        let closes: [(@MainActor () -> Void)?] = [nil, {}]
        for (index, close) in closes.enumerated() {
            let line = try ink(
                of: ClippedErrorLine(text: marks, style: style, close: close)
                    .font(style.font))
            #expect(line.inside > 0, "line \(index)")
            expectEqual(line.below, 0, "line \(index)")
        }
    }

    // MARK: - The installed modules

    // With the module host, the installed modules show above Developer mode while it's off, with
    // the hint, the three buttons and the empty line, and they stay when it's turned on.
    @Test func theInstalledSectionShowsWithAHostEvenWithDeveloperModeOff() async throws {
        let p = try await SettingsParts()
        let fake = FakeModules()
        p.model.links = SettingsLinks(modules: fake.links)
        let section = ModulesSection(model: p.model)
        #expect(section.available && !section.developerMode)
        await expectEqual(shownLabels(SectionRows(model: p.model, section: .modules)), everyRow)
        let shown = ShownModules(p.model)
        defer { shown.close() }
        await shown.wait { shown.shows(ModulesRows.installedEmpty) }
        for text in [
            "Installed modules", ModulesRows.installedHint, ModulesRows.installFromGitHubButton,
            ModulesRows.installFromFolderButton, ModulesRows.checkForUpdatesButton,
        ] {
            #expect(shown.shows(text), "\(text)")
        }
        #expect(!shown.shows(ModulesRows.loadButton))

        fake.installed = [notes]
        await shown.wait { shown.shows("Notes") }
        #expect(!shown.shows(ModulesRows.installedEmpty))
        expectEqual(section.installedRows, [notes])
        try await p.store.edit { $0.developerMode = true }
        await shown.wait { shown.shows(ModulesRows.loadButton) }
        #expect(shown.shows("Notes") && shown.shows(ModulesRows.emptyList))
        await expectEqual(shownLabels(SectionRows(model: p.model, section: .modules)), everyRow)
    }

    // A build with no module host shows no installed modules and no buttons, and nothing reaches
    // the install links.
    @Test func withNoHostNothingNewShows() async throws {
        let p = try await SettingsParts()
        try await p.store.edit { $0.developerMode = true }
        let fake = FakeModules()
        fake.available = false
        fake.installed = [notes]
        p.model.links = SettingsLinks(modules: fake.links)
        let section = ModulesSection(model: p.model)
        #expect(section.installedRows.isEmpty)
        let shown = ShownModules(p.model)
        defer { shown.close() }
        shown.host.layoutSubtreeIfNeeded()
        for text in [
            "Installed modules", ModulesRows.installedHint, ModulesRows.installFromGitHubButton,
            ModulesRows.installFromFolderButton, ModulesRows.checkForUpdatesButton,
            ModulesRows.installedEmpty, "Notes",
        ] {
            #expect(!shown.shows(text), "\(text)")
        }
        await section.installFromFolder()
        await section.installFromGitHub()
        await section.checkForUpdates()
        #expect(fake.folderInstalls == 0 && fake.gitHubInstalls == 0 && fake.checks == 0)
        #expect(ModulesLinks.none.installed().isEmpty)
    }

    // Each installed row shows its name, id and tier, its version and source, where it stands
    // with its updates, and Open and Remove, which reach the links with its id. Its own problem
    // shows under it with no close button.
    @Test func anInstalledRowShowsVersionSourceAndTier() async throws {
        expectEqual(
            ModulesRows.detail(version: "1.2.0", source: "owner-a/notes-module"),
            "1.2.0 · owner-a/notes-module")
        let p = try await SettingsParts()
        let fake = FakeModules()
        var broken = tasks
        broken.tier = "Trusted"
        broken.problem = "This module's files changed on disk after you installed it."
        fake.installed = [notes, broken]
        p.model.links = SettingsLinks(confirm: { _ in true }, modules: fake.links)
        let shown = ShownModules(p.model)
        defer { shown.close() }
        await shown.wait { shown.count("Open") == 2 }
        for text in [
            "Notes", "notes", "1.2.0 · owner-a/notes-module", "Standard", "Tasks", "tasks",
            "0.4.0 · ~/code/tasks-module", "Trusted", ModulesRows.upToDate, broken.problem ?? "",
        ] {
            #expect(shown.shows(text), "\(text)")
        }
        #expect(!shown.shows("Close"))
        // Neither asks for anything, so neither has an arrow.
        #expect(shown.button("Notes") == nil && shown.button("Tasks") == nil)
        let opens = shown.elements.filter { $0.role == .button && $0.label == "Open" }
        let removes = shown.elements.filter { $0.role == .button && $0.label == "Remove" }
        #expect(opens.count == 2 && removes.count == 2)
        for button in opens + removes { #expect(button.press()) }
        await shown.wait { fake.opened.count == 2 && fake.removed.count == 2 }
        #expect(Set(fake.opened) == ["notes", "tasks"] && Set(fake.removed) == ["notes", "tasks"])
    }

    // An entry this Bifrost can't use shows what it can be named by and why, in either list, with
    // only Remove to press.
    @Test func aHeldRowOnlyHasRemove() async throws {
        let p = try await SettingsParts()
        let fake = FakeModules()
        fake.installed = [
            InstalledModuleRow(
                id: "notes", name: "Notes", version: "3.0.0", source: "", tier: "",
                problem: ModulesRows.held, held: true),
            InstalledModuleRow(
                id: "maps", name: "maps", version: "", source: "", tier: "",
                problem: ModulesRows.held, held: true),
        ]
        fake.rows = [
            DevModuleRow(
                id: "ideas", name: "Ideas", folder: "~/code/ideas", problem: ModulesRows.held,
                tier: "", held: true)
        ]
        p.model.links = SettingsLinks(confirm: { _ in true }, modules: fake.links)
        try await p.store.edit { $0.developerMode = true }
        let shown = ShownModules(p.model)
        defer { shown.close() }
        await shown.wait { shown.count("Remove") == 3 }
        #expect(shown.shows("Notes") && shown.shows("3.0.0") && shown.shows("~/code/ideas"))
        expectEqual(shown.count(ModulesRows.held), 3)
        for text in ["Open", "Reload", "Standard", "Notes"] {
            #expect(shown.button(text) == nil, "\(text)")
        }
        for button in shown.elements where button.role == .button && button.label == "Remove" {
            #expect(button.press())
        }
        await shown.wait { fake.removed.count == 3 }
        expectEqual(Set(fake.removed), ["notes", "maps", "ideas"])
    }

    // A permission the module works without says so beside its name, and no other does.
    @Test func anOptionalPermissionSaysSo() async throws {
        let p = try await SettingsParts()
        let fake = FakeModules()
        var optional = notifyPermission
        optional.optional = true
        fake.installed = [
            InstalledModuleRow(
                id: "notes", name: "Notes", version: "1.2.0", source: "owner-a/notes-module",
                permissions: [optional, sessionsPermission])
        ]
        p.model.links = SettingsLinks(modules: fake.links)
        let shown = ShownModules(p.model)
        defer { shown.close() }
        await shown.wait { shown.button("Notes") != nil }
        expectEqual(shown.button("Notes")?.press(), true)
        await shown.wait { shown.shows(sessionsPermission.title) }
        expectEqual(shown.count("Optional"), 1)
    }

    // A newer version on offer shows Update to… with its version, which runs the update. The
    // button is off while it runs, and Remove isn't. A row with nothing on offer has no Update.
    @Test func anAvailableUpdateShowsItsButton() async throws {
        expectEqual(ModulesRows.updateButton("1.3.0"), "Update to 1.3.0…")
        let p = try await SettingsParts()
        let fake = FakeModules()
        var offered = notes
        offered.update = .available("1.3.0")
        fake.installed = [offered, tasks]
        p.model.links = SettingsLinks(modules: fake.links)
        let gate = TestGate()
        defer { gate.openAll() }
        fake.updateGate = gate
        let shown = ShownModules(p.model)
        defer { shown.close() }
        await shown.wait { shown.button("Update to 1.3.0…") != nil }
        expectEqual(shown.elements.filter { $0.label?.hasPrefix("Update to") == true }.count, 1)
        #expect(!shown.shows(ModulesRows.reviewButton))
        expectEqual(shown.button("Update to 1.3.0…")?.press(), true)
        #expect(await gate.waitUntilHolding())
        expectEqual(fake.updated, ["notes"])
        await shown.wait {
            shown.button("Update to 1.3.0…")?.object.isAccessibilityEnabled?() == false
        }
        #expect(ModulesSection(model: p.model).isWorking("notes"))
        let removes = shown.elements.filter { $0.role == .button && $0.label == "Remove" }
        #expect(removes.allSatisfy { $0.object.isAccessibilityEnabled?() == true })
        // A second press while it runs asks for nothing more.
        await ModulesSection(model: p.model).update("notes")
        expectEqual(fake.updated, ["notes"])
        gate.openAll()
        await shown.wait {
            shown.button("Update to 1.3.0…")?.object.isAccessibilityEnabled?() == true
        }
    }

    // Not now on a version that asks for more leaves the row saying so in the approved words,
    // with Review… in place of Update to…, which runs the update again so Heimdall's panel asks.
    @Test func aRowThatNeedsAllowSaysSoWithReview() async throws {
        let one = ModulesRows.needsAllow(version: "2.1.0", count: 1, current: "2.0.1")
        expectEqual(
            one, "2.1.0 asks for 1 more permission. 2.0.1 will remain active until you approve.")
        expectEqual(
            ModulesRows.needsAllow(version: "2.1.0", count: 2, current: "2.0.1"),
            "2.1.0 asks for 2 more permissions. 2.0.1 will remain active until you approve."
        )
        let p = try await SettingsParts()
        let fake = FakeModules()
        let reports = InstalledModuleRow(
            id: "reports", name: "Reports", version: "2.0.1", source: "owner-b/reports-module",
            update: .needsAllow(one))
        fake.installed = [reports]
        p.model.links = SettingsLinks(modules: fake.links)
        let shown = ShownModules(p.model)
        defer { shown.close() }
        await shown.wait { shown.shows(one) }
        #expect(!shown.elements.contains { $0.label?.hasPrefix("Update to") == true })
        expectEqual(shown.button(ModulesRows.reviewButton)?.press(), true)
        await shown.wait { fake.updated == ["reports"] }
    }

    // Go back to… names the version before, and runs the going back. Its refusal shows under the
    // row with a close button until it's closed. A row with no older version has no Go back.
    @Test func goBackNamesThePreviousVersion() async throws {
        expectEqual(ModulesRows.goBackButton("1.1.0"), "Go back to 1.1.0")
        let p = try await SettingsParts()
        let fake = FakeModules()
        var kept = notes
        kept.goBack = "1.1.0"
        fake.installed = [kept, tasks]
        p.model.links = SettingsLinks(modules: fake.links)
        let shown = ShownModules(p.model)
        defer { shown.close() }
        await shown.wait { shown.button("Go back to 1.1.0") != nil }
        expectEqual(shown.elements.filter { $0.label?.hasPrefix("Go back") == true }.count, 1)
        expectEqual(shown.button("Go back to 1.1.0")?.press(), true)
        await shown.wait { fake.wentBack == ["notes"] }

        let changed = "This module's files changed on disk after you installed it."
        fake.goBackAnswer = changed
        expectEqual(shown.button("Go back to 1.1.0")?.press(), true)
        await shown.wait { shown.shows(changed) }
        expectEqual(fake.wentBack, ["notes", "notes"])
        expectEqual(shown.element("Close")?.press(), true)
        await shown.wait { !shown.shows(changed) }
        #expect(p.model.modules.refusals.isEmpty)
    }

    // Check for updates calls its link, and stays off until every check has ended, while the
    // rows say they're checking. Then each row says what it found.
    @Test func checkForUpdatesCallsItsLink() async throws {
        let p = try await SettingsParts()
        let fake = FakeModules()
        fake.installed = [notes, tasks]
        p.model.links = SettingsLinks(modules: fake.links)
        let gate = TestGate()
        defer { gate.openAll() }
        fake.checkGate = gate
        let shown = ShownModules(p.model)
        defer { shown.close() }
        await shown.wait { shown.button(ModulesRows.checkForUpdatesButton) != nil }
        expectEqual(shown.button(ModulesRows.checkForUpdatesButton)?.press(), true)
        #expect(await gate.waitUntilHolding())
        expectEqual(fake.checks, 1)
        fake.installed = [notes, tasks].map {
            var row = $0
            row.update = .checking
            return row
        }
        await shown.wait {
            shown.count(ModulesRows.checking) == 2
                && shown.button(ModulesRows.checkForUpdatesButton)?.object
                    .isAccessibilityEnabled?() == false
        }
        await ModulesSection(model: p.model).checkForUpdates()
        expectEqual(fake.checks, 1)
        var found = notes
        found.update = .available("1.3.0")
        fake.installed = [found, tasks]
        gate.openAll()
        await shown.wait {
            shown.button(ModulesRows.checkForUpdatesButton)?.object.isAccessibilityEnabled?()
                == true
        }
        #expect(!shown.shows(ModulesRows.checking))
        #expect(shown.shows(ModulesRows.upToDate) && shown.button("Update to 1.3.0…") != nil)
    }

    // A refused install, from a folder or from GitHub, shows its reason under the buttons with a
    // close button, and the rows stay. The reason goes when it's closed, when a later install
    // works or when Settings closes, and a cancelled picker or dialog leaves it where it is.
    @Test func aFolderInstallRefusalShowsUnderTheButtons() async throws {
        let p = try await SettingsParts()
        let fake = FakeModules()
        fake.installed = [notes]
        p.model.links = SettingsLinks(modules: fake.links)
        let section = ModulesSection(model: p.model)
        let shown = ShownModules(p.model)
        defer { shown.close() }
        await shown.wait { shown.button(ModulesRows.installFromFolderButton) != nil }

        fake.folderAnswer = .refused(taken)
        expectEqual(shown.button(ModulesRows.installFromFolderButton)?.press(), true)
        await shown.wait { shown.shows(taken) }
        #expect(fake.folderInstalls == 1 && shown.shows("Notes"))
        expectEqual(shown.element("Close")?.press(), true)
        await shown.wait { !shown.shows(taken) }
        #expect(p.model.modules.installError == nil)

        await section.installFromFolder()
        await shown.wait { shown.shows(taken) }
        fake.folderAnswer = .cancelled
        await section.installFromFolder()
        expectEqual(p.model.modules.installError, taken)
        fake.gitHubAnswer = .refused(offline)
        expectEqual(shown.button(ModulesRows.installFromGitHubButton)?.press(), true)
        await shown.wait { shown.shows(offline) }
        #expect(fake.gitHubInstalls == 1 && !shown.shows(taken))
        fake.gitHubAnswer = .cancelled
        await section.installFromGitHub()
        expectEqual(p.model.modules.installError, offline)
        fake.gitHubAnswer = .loaded
        await section.installFromGitHub()
        await shown.wait { !shown.shows(offline) }

        fake.folderAnswer = .refused(taken)
        await section.installFromFolder()
        expectEqual(p.model.modules.installError, taken)
        p.model.windowClosed()
        #expect(p.model.modules.installError == nil)
    }

    // Use sample data shows only in an open dev row, never in an installed one, with its hint,
    // and turning it reaches its link. With sample data on, the row's problem shows under the
    // switch while the row's open, and under its line once it's closed.
    @Test func theSampleSwitchShowsOnlyOnDevRows() async throws {
        let p = try await SettingsParts()
        let fake = FakeModules()
        let missing = "This module's folder has no sample-data.json."
        var sampled = ideasAsking
        sampled.sampleData = true
        sampled.problem = missing
        var asking = notes
        asking.permissions = [notifyPermission]
        fake.installed = [asking]
        fake.rows = [sampled, quiet]
        p.model.links = SettingsLinks(modules: fake.links)
        try await p.store.edit { $0.developerMode = true }
        let section = ModulesSection(model: p.model)
        for id in ["notes", "ideas", "standup-board"] { section.toggle(id) }
        let shown = ShownModules(p.model)
        defer { shown.close() }
        func sampleBoxes() -> [Element] {
            shown.elements.filter {
                $0.role == .checkBox && $0.label == ModulesRows.sampleDataLabel
            }
        }
        await shown.wait { sampleBoxes().count == 2 }
        let boxes = sampleBoxes()
        expectEqual(Set(boxes.compactMap(\.number)), [0, 1])
        expectEqual(shown.count(ModulesRows.sampleDataHint), 2)
        // Notes' open row has its permission, and only the dev rows have a switch.
        expectEqual(shown.count(ModulesRows.permissionsHeading), 2)
        expectEqual(shown.count(missing), 1)
        for box in boxes { #expect(box.press()) }
        await shown.wait { fake.samples.count == 2 }
        expectEqual(
            Set(fake.samples.map { "\($0.module) \($0.value)" }),
            ["ideas false", "standup-board true"])

        section.toggle("ideas")
        section.toggle("standup-board")
        await shown.wait { sampleBoxes().isEmpty }
        #expect(!shown.shows(ModulesRows.sampleDataLabel))
        expectEqual(shown.count(missing), 1)
        #expect(shown.shows(notifyPermission.title))
    }

    // Why an update didn't go ahead comes from the row's update state, so it shows on the row
    // whether Update was pressed here or in the module's title bar. Its close button hides it,
    // and it shows again if a later check brings it back.
    @Test func anUpdateRefusalShowsOnTheRowWhereverItWasPressed() async throws {
        let p = try await SettingsParts()
        let fake = FakeModules()
        var failed = notes
        failed.update = .problem(offline)
        fake.installed = [failed]
        p.model.links = SettingsLinks(modules: fake.links)
        let section = ModulesSection(model: p.model)
        let shown = ShownModules(p.model)
        defer { shown.close() }
        await shown.wait { shown.shows(offline) }
        #expect(!shown.elements.contains { $0.label?.hasPrefix("Update to") == true })
        expectEqual(shown.element("Close")?.press(), true)
        await shown.wait { !shown.shows(offline) }
        #expect(section.refusal(of: failed) == nil)

        var checking = notes
        checking.update = .checking
        fake.installed = [checking]
        await shown.wait { shown.shows(ModulesRows.checking) }
        fake.installed = [failed]
        await shown.wait { shown.shows(offline) }
        expectEqual(section.refusal(of: failed), offline)

        // A Go back refusal shows in place of the update problem, and its close hides only
        // that, so the update problem then shows, until its own close.
        let changed = "This module's files changed on disk after you installed it."
        var both = failed
        both.goBack = "1.1.0"
        fake.installed = [both]
        fake.goBackAnswer = changed
        await section.goBack("notes")
        await shown.wait { shown.shows(changed) }
        #expect(!shown.shows(offline))
        expectEqual(shown.element("Close")?.press(), true)
        await shown.wait { shown.shows(offline) }
        #expect(!shown.shows(changed))
        expectEqual(shown.element("Close")?.press(), true)
        await shown.wait { !shown.shows(offline) }
    }

    // An update that failed for a reason that says nothing against the release keeps its offer:
    // the reason shows under the row with its close button while Update to… stays to try again,
    // or Review… with the line of a version that asks for more. Closing the reason leaves the
    // button.
    @Test func aFailedUpdateKeepsItsButtonWithTheReason() async throws {
        let p = try await SettingsParts()
        let fake = FakeModules()
        var retry = notes
        retry.update = .retry(version: "1.3.0", needsAllow: nil, problem: offline)
        fake.installed = [retry]
        p.model.links = SettingsLinks(modules: fake.links)
        let shown = ShownModules(p.model)
        defer { shown.close() }
        await shown.wait { shown.shows(offline) && shown.button("Update to 1.3.0…") != nil }
        #expect(!shown.shows(ModulesRows.reviewButton))
        expectEqual(shown.element("Close")?.press(), true)
        await shown.wait { !shown.shows(offline) }
        expectEqual(shown.button("Update to 1.3.0…")?.press(), true)
        await shown.wait { fake.updated == ["notes"] }

        let more = ModulesRows.needsAllow(version: "1.3.0", count: 1, current: "1.2.0")
        var review = notes
        review.update = .retry(version: "1.3.0", needsAllow: more, problem: offline)
        fake.installed = [review]
        await shown.wait { shown.shows(offline) && shown.shows(more) }
        #expect(!shown.elements.contains { $0.label?.hasPrefix("Update to") == true })
        expectEqual(shown.button(ModulesRows.reviewButton)?.press(), true)
        await shown.wait { fake.updated == ["notes", "notes"] }
    }

    // A Remove takes the row's Go back refusal and hidden problem with it, so another module
    // installed with the same id before Settings closes starts with neither.
    @Test func aRemovedRowLeavesNoLineForTheNextModuleWithItsId() async throws {
        let p = try await SettingsParts()
        let fake = FakeModules()
        var kept = notes
        kept.goBack = "1.1.0"
        fake.installed = [kept]
        p.model.links = SettingsLinks(confirm: { _ in true }, modules: fake.links)
        let section = ModulesSection(model: p.model)
        let changed = "This module's files changed on disk after you installed it."
        fake.goBackAnswer = changed
        await section.goBack("notes")
        expectEqual(section.refusal(of: kept), changed)
        var failed = notes
        failed.update = .problem(offline)
        p.model.modules.closed["notes"] = failed.update
        expectEqual(section.refusal(of: failed), changed)
        await section.remove("notes", named: "Notes")
        expectEqual(fake.removed, ["notes"])
        #expect(p.model.modules.refusals.isEmpty && p.model.modules.closed.isEmpty)
        #expect(section.refusal(of: kept) == nil)
        expectEqual(section.refusal(of: failed), offline)
    }

    // A slip beside Go back would delete everything the module stored, so Remove asks first and
    // names the module. With nothing to ask with it does nothing.
    @Test func removeAsksFirst() async throws {
        let p = try await SettingsParts()
        let fake = FakeModules()
        fake.installed = [notes]
        let asked = Recorder<ConfirmText>()
        p.model.links = SettingsLinks(
            confirm: { text in
                asked.record(text)
                return false
            }, modules: fake.links)
        let section = ModulesSection(model: p.model)
        await section.remove("notes", named: "Notes")
        #expect(asked.values.first?.title.contains("Notes") == true)
        p.model.links.confirm = nil
        await section.remove("notes", named: "Notes")
        #expect(fake.removed.isEmpty)
        p.model.links.confirm = { _ in true }
        await section.remove("notes", named: "Notes")
        expectEqual(fake.removed, ["notes"])
    }

    // With BIFROST_PICTURES=1, the page with an installed module, one of your own that's open and
    // one that couldn't be found, in .build/pictures, for a person to look at.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["BIFROST_PICTURES"] == "1"))
    func picture() async throws {
        let p = try await SettingsParts()
        let fake = FakeModules()
        fake.installed = [notes, tasks]
        fake.rows = [ideasAsking, standup]
        p.model.links = SettingsLinks(modules: fake.links)
        try await p.store.edit { $0.developerMode = true }
        ModulesSection(model: p.model).toggle("ideas")
        let shown = ShownModules(p.model)
        defer { shown.close() }
        await shown.wait { shown.shows(ModulesRows.permissionsHeading) }
        shown.host.setFrameSize(NSSize(width: 648, height: 1400))
        await shown.wait { shown.checkBox(notifyPermission.title) != nil }
        let image = try #require(
            Snapshot.image(of: shown.host, background: ThemeTokens.bg.nsColor))
        let folder = try Repo.root().appending(path: ".build/pictures")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Snapshot.png(image)?.write(to: folder.appending(path: "settings-modules.png"))
    }
}

// The pixels with any ink in the view drawn on nothing, and in a clear band under it. A clear
// pixel is a point with nothing behind it.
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
