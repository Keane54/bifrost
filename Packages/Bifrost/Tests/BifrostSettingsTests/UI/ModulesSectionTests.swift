import AppKit
import BifrostTestSupport
import Foundation
import Observation
import SwiftUI
import Testing

@testable import BifrostSettings

// Settings > Modules (docs/behaviour/settings.md, "Settings > Modules"): the later text in a build
// with no module host, the Developer mode check box, Load from folder… with its refusal, the list
// of loaded modules and the search. The module system is a fake set of links, so no test opens a
// folder picker, reads a folder or starts a host. The section shows in a window that's never
// ordered front, and the tests read it through its accessibility elements, which SwiftUI only
// builds while accessibility is on in the environment.

// The module system as the section sees it, with each action recorded.
@MainActor
@Observable
private final class FakeModules {
    var rows: [DevModuleRow] = []
    // How the next Load from folder… ends.
    var loadAnswer = ModuleLoad.loaded
    var loads = 0
    var opened: [String] = []
    var reloaded: [String] = []
    var removed: [String] = []
    var folderChecks = 0

    var links: ModulesLinks {
        ModulesLinks(
            available: { true }, rows: { self.rows },
            load: {
                self.loads += 1
                return self.loadAnswer
            }, open: { self.opened.append($0) },
            reload: {
                self.reloaded.append($0)
                return nil
            }, remove: { self.removed.append($0) }, checkFolders: { self.folderChecks += 1 })
    }
}

private let ideas = DevModuleRow(id: "ideas", name: "Ideas", folder: "~/code/ideas-module/dist")
private let standup = DevModuleRow(
    id: "standup-board", name: "Standup board", folder: "~/code/standup-board/dist",
    problem: "Bifrost couldn't find this module's folder.")
private let noManifest = "That folder has no bifrost-module.json."

// One accessibility element under the section: its label and its value.
@MainActor
private struct Element {
    let object: AnyObject
    let label: String?
    let value: String?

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
                    object: item, label: item.accessibilityLabel?() ?? nil,
                    value: value as? String))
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
}
