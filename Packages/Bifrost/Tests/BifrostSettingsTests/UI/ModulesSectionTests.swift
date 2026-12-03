import AppKit
import BifrostLook
import BifrostSessions
import BifrostTestSupport
import Foundation
import Observation
import SwiftUI
import Testing

@testable import BifrostSettings

// Settings > Modules (docs/behaviour/settings.md, "Settings > Modules"): the later text in a build
// with no module host and the hint in a Bifrost Dev build made without it, the Developer mode
// check box, Load from folder… with its refusal, the list of loaded modules with their tiers,
// permissions and module jobs, and the search. The module system is a fake set of links, so no
// test opens a folder picker, reads a folder or starts a host. The section shows in a window
// that's never ordered front, and the tests read it through its accessibility elements, which
// SwiftUI only builds while accessibility is on in the environment.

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
    var hostMissing = false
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

    var links: ModulesLinks {
        ModulesLinks(
            available: { self.available }, hostMissing: { self.hostMissing },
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
            setDailyCap: { self.caps.append(Change(module: $0, value: $1)) })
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
            rootView: ModulesSection(model: model).environment(\.accessibilityEnabled, true))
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

    // The model the Model menu shows as chosen, as accessibility reads it, or from its AppKit
    // pop-up button.
    func chosenModel() -> String? {
        if let chosen = elements.first(where: { $0.role == .popUpButton })?.value { return chosen }
        var next: [NSView] = [host]
        while let view = next.popLast() {
            if let menu = view as? NSPopUpButton { return menu.titleOfSelectedItem }
            next += view.subviews
        }
        return nil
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
    // A build with no module host keeps the later text, even with Developer mode on in the file,
    // and the search doesn't find the section by its row or its title.
    @Test func withNoHostTheSectionKeepsTheLaterText() async throws {
        let p = try await SettingsParts()
        try await p.store.edit { $0.developerMode = true }
        let section = ModulesSection(model: p.model)
        #expect(!section.available)
        let shown = ShownModules(p.model)
        defer { shown.close() }
        await shown.wait { shown.shows(LaterSection.text) }
        #expect(!shown.shows("Developer mode"))
        #expect(!shown.shows(ModulesRows.loadButton))
        for query in ["developer", "Modules"] {
            p.model.query = query
            #expect(p.model.content == .noMatch("No settings match \"\(query)\"."))
        }
    }

    // Off is the default, and then the check box with its hint is all the section shows, even
    // with modules on the list.
    @Test func withDeveloperModeOffOnlyTheSwitchShows() async throws {
        let p = try await SettingsParts()
        let fake = FakeModules()
        fake.rows = [ideas]
        p.model.links = SettingsLinks(modules: fake.links)
        p.model.showTab(.modules)
        let section = ModulesSection(model: p.model)
        #expect(section.available && !section.developerMode)
        #expect(section.moduleRows.isEmpty)
        #expect(await shownLabels(section) == ["Developer mode"])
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
        #expect(fake.loads == 0)
    }

    // On, Load from folder… shows under the hint with the empty line, and the loaded modules
    // replace that line, each with its name, id, folder and buttons, and its problem under it.
    // Showing the section looks for each module's folder again.
    @Test func withDeveloperModeOnTheRowsAndLoadShow() async throws {
        let p = try await SettingsParts()
        let fake = FakeModules()
        p.model.links = SettingsLinks(modules: fake.links)
        p.model.showTab(.modules)
        try await p.store.edit { $0.developerMode = true }
        let section = ModulesSection(model: p.model)
        #expect(await shownLabels(section) == ["Developer mode"])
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
        #expect(shown.element("Open")?.press() == true)
        #expect(shown.element("Reload")?.press() == true)
        #expect(shown.element("Remove")?.press() == true)
        await shown.wait { fake.reloaded == ["ideas"] }
        #expect(fake.opened == ["ideas"])
        #expect(fake.removed == ["ideas"])

        // Two rows, and the second one's problem shows with no close button.
        fake.rows = [ideas, standup]
        await shown.wait { shown.count("Open") == 2 }
        #expect(shown.count("Reload") == 2 && shown.count("Remove") == 2)
        for text in ["Standup board", "standup-board", "~/code/standup-board/dist"] {
            #expect(shown.shows(text), "\(text)")
        }
        #expect(shown.shows("Bifrost couldn't find this module's folder."))
        #expect(!shown.shows("Close"))
        #expect(section.moduleRows == [ideas, standup])
    }

    // A refused load shows its reason under the button, with a close button, and the list stays
    // as it was. The reason goes when it's closed, when a later load works, when Developer mode
    // goes off, or when Settings closes, and a cancelled picker leaves it where it is.
    @Test func aLoadRefusalShowsUnderTheButton() async throws {
        let p = try await SettingsParts()
        let fake = FakeModules()
        fake.rows = [ideas]
        p.model.links = SettingsLinks(modules: fake.links)
        p.model.showTab(.modules)
        try await p.store.edit { $0.developerMode = true }
        let section = ModulesSection(model: p.model)
        let shown = ShownModules(p.model)
        defer { shown.close() }
        await shown.wait { shown.shows(ModulesRows.loadButton) }

        fake.loadAnswer = .refused(noManifest)
        #expect(shown.element(ModulesRows.loadButton)?.press() == true)
        await shown.wait { shown.shows(noManifest) }
        #expect(fake.loads == 1)
        #expect(shown.shows("Ideas") && !shown.shows(ModulesRows.emptyList))
        #expect(shown.element("Close")?.press() == true)
        await shown.wait { !shown.shows(noManifest) }
        #expect(p.model.modules.loadError == nil)

        await section.load()
        await shown.wait { shown.shows(noManifest) }
        fake.loadAnswer = .cancelled
        await section.load()
        #expect(p.model.modules.loadError == noManifest)
        #expect(shown.shows(noManifest))
        fake.loadAnswer = .loaded
        await section.load()
        await shown.wait { !shown.shows(noManifest) }
        #expect(fake.loads == 4)

        fake.loadAnswer = .refused(noManifest)
        await section.load()
        #expect(p.model.modules.loadError == noManifest)
        try await p.store.edit { $0.developerMode = false }
        await waitUntil { p.model.modules.loadError == nil }
        try await p.store.edit { $0.developerMode = true }
        await section.load()
        #expect(p.model.modules.loadError == noManifest)
        p.model.panelClosed()
        #expect(p.model.modules.loadError == nil)
    }

    // With the module host, the search finds Developer mode by its label, and the section by its
    // title. With none, it finds neither.
    @Test func theSearchFindsDeveloperMode() async throws {
        let p = try await SettingsParts()
        #expect(p.model.index.first { $0.id == .modules } == nil)
        p.model.query = "developer"
        #expect(p.model.content == .noMatch("No settings match \"developer\"."))
        let fake = FakeModules()
        p.model.links = SettingsLinks(modules: fake.links)
        #expect(p.model.index.first { $0.id == .modules }?.rows.map(\.id) == ["Developer mode"])
        let hit = SearchHit(id: .modules, title: "Modules", whole: false, rows: ["Developer mode"])
        #expect(p.model.hits?.first { $0.id == .modules } == hit)
        #expect(await shownLabels(ModulesSection(model: p.model)) == ["Developer mode"])
        p.model.query = "modules"
        #expect(p.model.hits?.first { $0.id == .modules }?.whole == true)
        p.model.query = "load"
        #expect(p.model.hits?.contains { $0.id == .modules } != true)
    }

    // A folder in the home shows the home as "~". Another folder, or one whose name only starts
    // with the home's, stays as it is.
    @Test func theFolderShowsTheHomeAsATilde() {
        let home = "/Users/someone"
        #expect(ModulesRows.shortFolder("/Users/someone/code/x", home: home) == "~/code/x")
        #expect(ModulesRows.shortFolder("/Users/someone", home: home + "/") == "~")
        #expect(ModulesRows.shortFolder("/Users/someone2/x", home: home) == "/Users/someone2/x")
        #expect(ModulesRows.shortFolder("/opt/modules/x", home: home) == "/opt/modules/x")
        #expect(ModulesRows.shortFolder("/x", home: "/") == "/x")
    }

    // Each row shows its tier after the id. A module that asks for permissions gets an arrow that
    // opens its row, with each permission's title and the author's reason under it in quotes, and
    // a second press closes it. A module that asks for nothing has no arrow.
    @Test func aRowShowsItsTierAndPermissionsWithReasons() async throws {
        let p = try await SettingsParts()
        let fake = FakeModules()
        fake.rows = [ideasAsking, quiet]
        p.model.links = SettingsLinks(modules: fake.links)
        p.model.showTab(.modules)
        try await p.store.edit { $0.developerMode = true }
        let section = ModulesSection(model: p.model)
        let shown = ShownModules(p.model)
        defer { shown.close() }
        await shown.wait { shown.count("Open") == 2 }
        #expect(shown.count("Standard") == 2)
        #expect(shown.button("Ideas") != nil)
        #expect(shown.button("Standup board") == nil)
        #expect(!shown.shows(ModulesRows.permissionsHeading))
        #expect(!shown.shows(notifyPermission.title))

        #expect(shown.button("Ideas")?.press() == true)
        await shown.wait { shown.shows(ModulesRows.permissionsHeading) }
        #expect(section.isOpen("ideas") && !section.isOpen("standup-board"))
        for permission in ideasAsking.permissions {
            #expect(shown.shows(permission.title), "\(permission.id)")
            #expect(shown.shows(quoted(permission.reason)), "\(permission.id)")
        }
        #expect(shown.count(ModulesRows.permissionsHeading) == 1)

        #expect(shown.button("Ideas")?.press() == true)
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
        p.model.showTab(.modules)
        try await p.store.edit { $0.developerMode = true }
        ModulesSection(model: p.model).toggle("ideas")
        let shown = ShownModules(p.model)
        defer { shown.close() }
        await shown.wait { shown.checkBox(sessionsPermission.title) != nil }
        #expect(shown.checkBox(notifyPermission.title)?.number == 1)
        #expect(shown.checkBox(sessionsPermission.title)?.number == 0)
        #expect(shown.checkBox(notifyPermission.title)?.press() == true)
        #expect(shown.checkBox(sessionsPermission.title)?.press() == true)
        await shown.wait { fake.switched.count == 2 }
        #expect(
            fake.switched == [
                Switched(module: "ideas", permission: "notify", on: false),
                Switched(module: "ideas", permission: "read-sessions", on: true),
            ])
        // A change elsewhere in the row shows once the section has drawn the newest rows, and the
        // boxes still read what the module system says.
        var drawn = ideasAsking
        drawn.permissions[2].reason = "Drawn again."
        fake.rows = [drawn]
        await shown.wait { shown.shows(quoted("Drawn again.")) }
        #expect(shown.checkBox(notifyPermission.title)?.number == 1)
        #expect(shown.checkBox(sessionsPermission.title)?.number == 0)

        var switched = drawn
        switched.permissions[0].on = false
        switched.permissions[1].on = true
        fake.rows = [switched]
        await shown.wait {
            shown.checkBox(notifyPermission.title)?.number == 0
                && shown.checkBox(sessionsPermission.title)?.number == 1
        }
        #expect(fake.switched.count == 2)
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
        p.model.showTab(.modules)
        try await p.store.edit { $0.developerMode = true }
        ModulesSection(model: p.model).toggle("ideas")
        let shown = ShownModules(p.model)
        defer { shown.close() }
        await shown.wait { shown.checkBox(auto.title) != nil }
        let box = try #require(shown.checkBox(auto.title))
        #expect(box.object.isAccessibilityEnabled?() == false)
        #expect(shown.checkBox(jobsOff.title)?.object.isAccessibilityEnabled?() == true)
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
        p.model.showTab(.modules)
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
        #expect(shown.count(ModulesRows.permissionsHeading) == 2)
        #expect(shown.count(ModulesRows.jobsHeading) == 1)
        #expect(shown.shows(ModulesRows.modelLabel) && shown.shows(ModulesRows.dailyCapLabel))

        section.toggle("ideas")
        await shown.wait { !shown.shows(ModulesRows.jobsHeading) }
        #expect(shown.count(ModulesRows.permissionsHeading) == 1)
    }

    // The model choices are the New session dialog's, the menu shows the module's model, and a
    // choice reaches setModel. The cap field sets a whole number from 1 to 500 when its edit
    // ends, and ignores anything else, or the cap it already has, then shows the saved cap again.
    @Test func theModelAndCapCallTheirLinks() async throws {
        #expect(ModulesSection.modelChoices.map(\.text) == ["Default", "Opus", "Sonnet", "Haiku"])
        #expect(ModulesSection.modelChoices.map(\.value) == [.standard, .opus, .sonnet, .haiku])
        #expect(ModulesSection.dailyCap(" 12 ") == 12)
        #expect(ModulesSection.dailyCap("1e2") == 100)
        for text in ["0", "501", "-1", "2.5", "ten", ""] {
            #expect(ModulesSection.dailyCap(text) == nil, "\(text)")
        }

        let p = try await SettingsParts()
        let fake = FakeModules()
        fake.rows = [ideasAsking]
        p.model.links = SettingsLinks(modules: fake.links)
        p.model.showTab(.modules)
        try await p.store.edit { $0.developerMode = true }
        let section = ModulesSection(model: p.model)
        section.toggle("ideas")
        section.setModel("ideas", .opus)
        #expect(fake.models == [Change(module: "ideas", value: .opus)])

        let shown = ShownModules(p.model)
        defer { shown.close() }
        await shown.wait { shown.field(ModulesRows.dailyCapLabel) != nil }
        let field = try #require(shown.field(ModulesRows.dailyCapLabel))
        #expect(field.stringValue == "50")
        #expect(shown.chosenModel() == "Default")
        for text in ["0", "501", "-3", "2.5", "ten", "", "50"] {
            shown.type(text, into: field)
        }
        #expect(fake.caps.isEmpty)
        await shown.wait { field.stringValue == "50" }
        for text in ["120", " 7 ", "1", "500"] {
            shown.type(text, into: field)
        }
        #expect(fake.caps == [120, 7, 1, 500].map { Change(module: "ideas", value: $0) })
        await shown.wait { field.stringValue == "50" }

        var opus = ideasAsking
        opus.jobs?.model = .opus
        fake.rows = [opus]
        await shown.wait { shown.chosenModel() == "Opus" }
        #expect(fake.models.count == 1)
    }

    // The Module jobs heading reads how many jobs have run today out of the cap, and follows the
    // module system as the count and the cap change.
    @Test func theJobCountReadsUsedOfCap() async throws {
        #expect(ModulesRows.jobsToday(used: 3, cap: 50) == "3 of 50 today")
        #expect(ModulesRows.jobsToday(used: 0, cap: 1) == "0 of 1 today")
        let p = try await SettingsParts()
        let fake = FakeModules()
        fake.rows = [ideasAsking]
        p.model.links = SettingsLinks(modules: fake.links)
        p.model.showTab(.modules)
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

    // A Bifrost Dev build made without the module host says how to build it in place of the
    // later text, and the search still doesn't look at the section. Any other build with no host
    // keeps the later text.
    @Test func withNoHostInDevTheHintShows() async throws {
        #expect(!ModulesLinks.none.hostMissing())
        let p = try await SettingsParts()
        let fake = FakeModules()
        fake.available = false
        fake.hostMissing = true
        p.model.links = SettingsLinks(modules: fake.links)
        try await p.store.edit { $0.developerMode = true }
        let shown = ShownModules(p.model)
        defer { shown.close() }
        await shown.wait { shown.shows(ModulesRows.noHostHint) }
        #expect(!shown.shows(LaterSection.text))
        #expect(!shown.shows("Developer mode"))
        #expect(!shown.shows(ModulesRows.loadButton))
        p.model.query = "modules"
        #expect(p.model.content == .noMatch("No settings match \"modules\"."))
        p.model.query = ""

        fake.hostMissing = false
        await shown.wait { shown.shows(LaterSection.text) }
        #expect(!shown.shows(ModulesRows.noHostHint))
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
        #expect(line.below == 0)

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
            #expect(info.below == 0, "row \(index)")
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
                of: ClippedErrorLine(text: marks, metrics: style.metrics, close: close)
                    .font(style.font))
            #expect(line.inside > 0, "line \(index)")
            #expect(line.below == 0, "line \(index)")
        }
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
