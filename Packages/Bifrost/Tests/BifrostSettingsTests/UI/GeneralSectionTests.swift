import AppKit
import BifrostFoundation
import BifrostLayout
import BifrostLook
import BifrostSessions
import BifrostTestSupport
import Foundation
import Observation
import SwiftUI
import Synchronization
import Testing

@testable import BifrostKeyboard
@testable import BifrostSettings

// SwiftUI has a type of the same name.
private typealias Settings = BifrostSettings.Settings

// The rows of Bifrost itself (docs/behaviour/settings.md, "Where each row lives"): their labels,
// controls and hints, the saves of the rows, the installed apps of the two app menus, the note of
// the login item, the display mode and the layout. The tests that show views use a window that is
// never ordered front. The app finder of a test reads a fake list of paths, never the disk.
@MainActor
@Suite("Settings > General", .serialized, .testTimeLimit, .tags(.window))
struct GeneralSectionTests {
    // The paths of the installed apps of the fake finder: Finder, Zed in the home, Warp and
    // Terminal. VS Code, Ghostty and iTerm2 are not installed.
    nonisolated private static let installed: Set<String> = [
        "/System/Library/CoreServices/Finder.app", "/Users/test/Applications/Zed.app",
        "/Applications/Warp.app", "/System/Applications/Utilities/Terminal.app",
    ]

    nonisolated private static func fakeFinder(_ terminal: TerminalAppID?) -> GeneralApps {
        GeneralApps.find(
            home: URL(filePath: "/Users/test", directoryHint: .isDirectory), terminal: terminal,
            exists: { installed.contains($0) })
    }

    @Test func eachGeneralRowShowsItsLabel() async throws {
        let p = try await SettingsParts()
        let labels = await shownLabels(SectionRows(model: p.model, section: .general))
        expectEqual(labels.count, GeneralRow.allCases.count)
        expectEqual(Set(labels), Set(GeneralRow.allCases.map(\.rawValue)))
    }

    // The background shifts slowly. A check row with a friendly hint turns the motion off.
    @Test func theAnimatedBackgroundRowHasItsHint() async throws {
        expectEqual(
            GeneralSection.hint(.animatedBackground),
            "Slowly shifting colours behind the panels. Turn it off to save battery.")
        expectEqual(GeneralSection.checkSetting(.animatedBackground), \Settings.animatedBackground)
        let p = try await SettingsParts()
        let section = GeneralSection(model: p.model)
        await expectEqual(section.setCheck(.animatedBackground, false)?.value, true)
        #expect(!p.store.settings.animatedBackground)
    }

    // Each check row saves its own setting, and only that one. Account usage has its hint.
    @Test func eachCheckRowSavesItsSetting() async throws {
        let p = try await SettingsParts()
        let section = GeneralSection(model: p.model)
        let checks: [(GeneralRow, WritableKeyPath<Settings, Bool>)] = [
            (.rowFlash, \.rowFlash), (.notifications, \.notifications),
            (.redBoxSound, \.redBoxSound), (.startAtLogin, \.startAtLogin),
            (.accountUsage, \.accountUsage), (.animatedBackground, \.animatedBackground),
        ]
        expectEqual(GeneralRow.allCases.filter { GeneralSection.checkSetting($0) != nil }.count, 6)
        for (row, setting) in checks {
            expectEqual(GeneralSection.checkSetting(row), setting)
            var expected = p.store.settings
            expected[keyPath: setting].toggle()
            await expectEqual(section.setCheck(row, expected[keyPath: setting])?.value, true)
            expectEqual(p.store.settings, expected, "\(row)")
        }
        expectEqual(
            GeneralSection.hint(.accountUsage),
            "Usage from all your devices. Reads the Claude Code login from the Keychain, macOS may "
                + "ask to allow this.")
        #expect(GeneralSection.hint(.startAtLogin) == nil)
    }

    // The scale saves, and the rows zoom with it, as the canvas does.
    @Test func aScaleChangeZoomsTheRows() async throws {
        let p = try await SettingsParts()
        let section = GeneralSection(model: p.model)
        let rows = SectionRows(model: p.model, section: .general)
        UITestApp.prepare()
        let before = NSHostingView(rootView: rows).fittingSize
        expectEqual(
            CanvasMetrics.scaleChoices.map(GeneralSection.scaleText),
            ["80%", "90%", "100%", "110%", "120%", "130%", "140%", "150%"])
        #expect(await section.choose(scale: 120).value)
        expectEqual(p.store.settings.interfaceScale, 120)
        let after = NSHostingView(rootView: rows).fittingSize
        #expect(after.height > before.height * 1.1)
        expectEqual(GeneralSection.transparencyText(0), "0% (solid)")
        expectEqual(GeneralSection.transparencyText(15), "15%")
        #expect(await section.choose(transparency: 30).value)
        expectEqual(p.store.settings.panelTransparency, 30)
    }

    // The Poll interval row edits the setting. The registry follows the setting
    // (AppServicesTests).
    @Test func aPollChangeReachesTheRegistry() async throws {
        let p = try await SettingsParts()
        let section = GeneralSection(model: p.model)
        expectEqual(
            Settings.pollChoices.map(GeneralSection.pollText),
            ["1 second", "2 seconds", "3 seconds", "5 seconds", "10 seconds"])
        #expect(await section.choose(poll: 5).value)
        expectEqual(p.store.settings.pollSeconds, 5)
    }

    // The Terminal app select offers Automatic, then the installed terminal apps in their order.
    // A saved app that is not installed shows with its name, and says so after the first find.
    @Test func theTerminalSelectListsTheInstalledTerminals() async throws {
        let p = try await SettingsParts()
        let section = GeneralSection(model: p.model)
        expectEqual(section.terminalChoices, [RowChoice(nil, GeneralSection.autoTerminal)])
        #expect(await section.choose(terminalApp: .ghostty).value)
        expectEqual(section.terminalChoices.last, RowChoice(.ghostty, "Ghostty"))
        p.model.links.appFinder = Self.fakeFinder
        await p.model.findApps()
        expectEqual(
            section.terminalChoices,
            [
                RowChoice(nil, GeneralSection.autoTerminal), RowChoice(.warp, "Warp"),
                RowChoice(.terminal, "Terminal"), RowChoice(.ghostty, "Ghostty (not installed)"),
            ])
        #expect(await section.choose(terminalApp: .terminal).value)
        expectEqual(p.store.settings.terminalApp, .terminal)
        expectEqual(section.terminalChoices.count, 3)
    }

    // A search shows the two menus from any page, and an app can be installed while Bifrost runs,
    // so each open of the window looks for them, and so does a new Terminal app.
    @Test func eachOpenOfTheWindowFindsTheApps() async throws {
        let p = try await SettingsParts()
        p.model.links.appFinder = Self.fakeFinder
        #expect(p.model.apps == nil)
        p.model.windowOpened()
        #expect(await waitUntil { p.model.apps?.projectApps.map(\.id) == [.finder, .zed, .warp] })
        #expect(await GeneralSection(model: p.model).choose(terminalApp: .terminal).value)
        #expect(
            await waitUntil { p.model.apps?.projectApps.map(\.id) == [.finder, .zed, .terminal] })
    }

    // The terminal shows SF Mono in place of a family that this Mac doesn't have.
    @Test func aFontThatIsNotInstalledSaysSo() {
        for family in ["SF Mono", "sf mono", "Menlo"] {
            #expect(GeneralSection.fontNote(family) == nil, "\(family)")
        }
        #expect(GeneralSection.fontNote("Menlo Sans Nowhere") != nil)
    }

    // The default app of Open project is never Finder: Finder is not a choice, even when it is
    // installed. The terminal app of the choices follows the Terminal app setting.
    @Test func theProjectAppSelectHasNoFinder() async throws {
        let p = try await SettingsParts()
        p.model.links.appFinder = Self.fakeFinder
        await p.model.findApps()
        let section = GeneralSection(model: p.model)
        expectEqual(p.model.apps?.projectApps.map(\.id), [.finder, .zed, .warp])
        expectEqual(
            section.projectChoices,
            [
                RowChoice(nil, GeneralSection.autoProject), RowChoice(.zed, "Zed"),
                RowChoice(.warp, "Warp"),
            ])
        #expect(await section.choose(terminalApp: .terminal).value)
        await p.model.findApps()
        expectEqual(section.projectChoices.map(\.value), [nil, .zed, .terminal])
        #expect(await section.choose(projectApp: .zed).value)
        expectEqual(p.store.settings.projectApp, .zed)
        expectEqual(section.shownProjectApp, .zed)
    }

    // The list of Open project has only the chosen terminal app. A saved default app that is an
    // installed terminal app, but not the chosen one, shows its name with no "(not installed)".
    @Test func anInstalledSavedAppShowsItsPlainName() async throws {
        let p = try await SettingsParts()
        p.model.links.appFinder = Self.fakeFinder
        let section = GeneralSection(model: p.model)
        #expect(await section.choose(terminalApp: .warp).value)
        await p.model.findApps()
        #expect(await section.choose(projectApp: .warp).value)
        expectEqual(section.projectChoices.last, RowChoice(.warp, "Warp"))
        #expect(await section.choose(terminalApp: .terminal).value)
        await p.model.findApps()
        expectEqual(p.model.apps?.projectApps.map(\.id), [.finder, .zed, .terminal])
        expectEqual(
            section.projectChoices,
            [
                RowChoice(nil, GeneralSection.autoProject), RowChoice(.zed, "Zed"),
                RowChoice(.terminal, "Terminal"), RowChoice(.warp, "Warp"),
            ])
        #expect(await section.choose(projectApp: .vscode).value)
        expectEqual(section.projectChoices.last, RowChoice(.vscode, "VS Code (not installed)"))
    }

    // A file of an older app can hold Finder as the default app. The select shows Automatic for
    // it, and has no Finder choice.
    @Test func aSavedFinderShowsAsAutomatic() async throws {
        let p = try await SettingsParts()
        p.model.links.appFinder = Self.fakeFinder
        await p.model.findApps()
        let section = GeneralSection(model: p.model)
        #expect(await section.choose(projectApp: .finder).value)
        expectEqual(p.store.settings.projectApp, .finder)
        #expect(section.shownProjectApp == nil)
        #expect(!section.projectChoices.contains { $0.value == .finder })
        expectEqual(section.projectChoices.first, RowChoice(nil, GeneralSection.autoProject))
    }

    // The family field saves its trimmed text when its edit ends, and not while the user types.
    // A refused family shows its reason on the row, and the field keeps it to be put right.
    @Test func aFontFamilyDraftSavesAtTheBlur() async throws {
        let s = try await ShownSettings(.appearance)
        defer { s.close() }
        let family = try #require(await s.field("Terminal font family"))
        expectEqual(family.stringValue, "SF Mono")
        s.type("  Menlo  ", into: family)
        expectEqual(s.store.settings.terminalFont.family, "SF Mono")
        #expect(s.window.makeFirstResponder(nil))
        #expect(await waitUntil { s.store.settings.terminalFont.family == "Menlo" })
        // The field ends its draft in a task after the save, so the test waits with no thread.
        #expect(await waitUntil { family.stringValue == "Menlo" })
        s.type("Bad;Font", into: family)
        #expect(s.window.makeFirstResponder(nil))
        expectEqual(s.model.error(of: .general(.font)), SettingsRefusal.fontFamily.message)
        expectEqual(s.store.settings.terminalFont.family, "Menlo")
        expectEqual(family.stringValue, "Bad;Font")
        // A family of the menu saves at once. A draft of the field saves first, so the draft
        // cannot replace the pick at a later blur.
        expectEqual(GeneralSection.fontFamilies, ["SF Mono", "Menlo", "Monaco", "Courier New"])
        s.type("Courier New", into: family)
        #expect(await GeneralSection(model: s.model).choose(fontFamily: "Monaco").value)
        expectEqual(s.store.settings.terminalFont.family, "Monaco")
        #expect(s.model.error(of: .general(.font)) == nil)
        #expect(s.window.firstResponder === s.window)
        #expect(await waitUntil { family.stringValue == "Monaco" })
        #expect(s.window.makeFirstResponder(family))
        #expect(s.window.makeFirstResponder(nil))
        await s.store.waitForWrites()
        expectEqual(s.store.settings.terminalFont.family, "Monaco")
    }

    // The size and the family are in one row. The refused size still stops the close, with its
    // reason, after a family saved.
    @Test func aRefusedSizeKeepsItsReasonWhenTheFamilySaves() async throws {
        let s = try await ShownSettings(.appearance)
        defer { s.close() }
        let row = SettingsRowID.general(.font)
        let size = try #require(await s.field("Terminal font size"))
        let family = try #require(await s.field("Terminal font family"))
        s.type("200", into: size)
        #expect(s.window.makeFirstResponder(nil))
        let reason = try #require(s.model.error(of: row))
        s.type("Menlo", into: family)
        #expect(s.window.makeFirstResponder(nil))
        #expect(await waitUntil { s.store.settings.terminalFont.family == "Menlo" })
        // The close waits for the end of that save.
        await expectEqual(s.model.saveAndClose(), false)
        expectEqual(s.model.error(of: row), reason)
        expectEqual(s.model.errorText(of: row), SettingsModel.notSaved(reason))
        #expect(await render(s.host) { family.isEnabled && size.isEnabled })
        // A refused family goes with a pick from the menu, and the reason of the size is left.
        s.type("Bad;Font", into: family)
        #expect(s.window.makeFirstResponder(nil))
        #expect(await GeneralSection(model: s.model).choose(fontFamily: "Monaco").value)
        #expect(await waitUntil { family.stringValue == "Monaco" })
        expectEqual(s.model.error(of: row), reason)
        s.type("14", into: size)
        #expect(s.window.makeFirstResponder(nil))
        #expect(await waitUntil { s.model.error(of: row) == nil })
        #expect(await s.model.saveAndClose())
        expectEqual(s.store.settings.terminalFont.size, 14)
    }

    // The size field and the number rows refuse a text that is not a whole number in their
    // range, with the range, before a save starts.
    @Test func aNumberOutsideItsRangeIsRefusedWithTheRange() async throws {
        var settings = Settings()
        guard case .refused(let reason) = GeneralSection.saveSize("30") else {
            Issue.record("A size of 30 saved.")
            return
        }
        expectEqual(reason, "Enter a whole number from 9 to 24.")
        guard case .edit(let change) = GeneralSection.saveSize("14") else {
            Issue.record("A size of 14 was refused.")
            return
        }
        change(&settings)
        expectEqual(settings.terminalFont.size, 14)
        guard case .refused(let escalation) = NumberRow.save("500", range: 0...120, { _, _ in })
        else {
            Issue.record("An escalation of 500 saved.")
            return
        }
        expectEqual(escalation, "Enter a whole number from 0 to 120.")
        guard case .refused = GeneralSection.saveFamily("   ") else {
            Issue.record("An empty family saved.")
            return
        }
    }

    // Why the last change of the login item failed shows under Start at login. A login item that
    // waits for the approval gets the button to the Login Items of System Settings.
    @Test func theLoginItemProblemShowsUnderStartAtLogin() async throws {
        let p = try await SettingsParts()
        let section = GeneralSection(model: p.model)
        let rows = SectionRows(model: p.model, section: .general)
        UITestApp.prepare()
        let plain = NSHostingView(rootView: rows).fittingSize
        #expect(section.loginItemNote == nil)
        let links = LinkValues()
        p.model.links.loginItemProblem = { links.problem }
        p.model.links.openLoginItems = { links.opened += 1 }
        links.problem = .needsApproval
        expectEqual(
            section.loginItemNote,
            LoginItemNote(text: LoginItemError.needsApproval.message, opensSettings: true))
        section.openLoginItems()
        expectEqual(links.opened, 1)
        #expect(NSHostingView(rootView: rows).fittingSize.height > plain.height)
        links.problem = .failed(code: 5)
        expectEqual(
            section.loginItemNote,
            LoginItemNote(
                text: LoginItemError.failed(code: 5).message, opensSettings: false))
        links.problem = nil
        #expect(section.loginItemNote == nil)
    }

    // Account usage says under its row why it gets no updates.
    @Test(arguments: [AccountUsageProblem.notAllowed, .noLogin])
    func theProblemOfAccountUsageShowsUnderItsRow(problem: AccountUsageProblem) async throws {
        let p = try await SettingsParts()
        let rows = SectionRows(model: p.model, section: .general)
        UITestApp.prepare()
        let plain = NSHostingView(rootView: rows).fittingSize
        let links = LinkValues()
        p.model.links.accountUsageProblem = { links.usageProblem }
        links.usageProblem = problem
        #expect(NSHostingView(rootView: rows).fittingSize.height > plain.height)
        links.usageProblem = nil
        expectEqual(NSHostingView(rootView: rows).fittingSize.height, plain.height)
    }

    // The display mode is not a setting: the row asks the window for the mode and changes no
    // setting.
    @Test func theDisplayModeRowAsksTheWindow() async throws {
        let p = try await SettingsParts()
        let section = GeneralSection(model: p.model)
        expectEqual(
            GeneralSection.displayChoices.map(\.text), ["Window", "Borderless", "Fullscreen"])
        let links = LinkValues()
        p.model.links.requestDisplayMode = { links.modes.append($0) }
        let before = p.store.settings
        section.choose(displayMode: .fullscreen)
        expectEqual(links.modes, [.fullscreen])
        expectEqual(p.store.settings, before)
    }

    // The layout isn't a setting either: the row shows the mode of the link, with its hint, and
    // asks the shell to switch, changing no setting.
    @Test func theLayoutRowAsksTheShell() async throws {
        let p = try await SettingsParts()
        let section = GeneralSection(model: p.model)
        expectEqual(GeneralSection.layoutChoices.map(\.text), ["Panels", "Fixed"])
        expectEqual(GeneralSection.layoutChoices.map(\.value), [.panels, .fixed])
        expectEqual(
            GeneralSection.hint(.layoutMode),
            "Fixed puts your sessions, the chat and Reviews in three set columns.")
        expectEqual(p.model.links.layoutMode(), .panels)
        let links = LinkValues()
        p.model.links.requestLayoutMode = { links.layouts.append($0) }
        let before = p.store.settings
        section.choose(layoutMode: .fixed)
        expectEqual(links.layouts, [.fixed])
        expectEqual(p.store.settings, before)
    }

    // MARK: - The Overview

    // Each choice saves, and what only counts for folder tabs in Panels says so elsewhere.
    @Test func theRowsOfTheOverviewSaveAndSayWhatTheyNeed() async throws {
        let p = try await SettingsParts()
        let section = GeneralSection(model: p.model)
        let style = SettingsRow.general(.overviewStyle)
        let size = SettingsRow.general(.overviewSize)
        #expect(p.model.unmet(style) == nil)
        expectEqual(p.model.unmet(size), .folderTabs)
        #expect(await section.choose(.tabs, for: .overviewStyle, \.overview.style).value)
        #expect(await section.choose(.side, for: .overviewPosition, \.overview.position).value)
        #expect(await section.choose(.compact, for: .overviewSize, \.overview.size).value)
        expectEqual(
            p.store.settings.overview,
            OverviewLook(style: .tabs, position: .side, size: .compact))
        #expect(p.model.unmet(size) == nil && p.model.isChanged(size))
        p.model.links.layoutMode = { .fixed }
        expectEqual(p.model.unmet(style), .panels)
        expectEqual(p.model.unmet(size), .panels)
    }

    // MARK: - Helpers

    // The values that the closures of the links of a test read and record: the login item, the
    // display mode and the layout.
    @MainActor
    private final class LinkValues {
        var problem: LoginItemError?
        var usageProblem: AccountUsageProblem?
        var opened = 0
        var modes: [DisplayMode] = []
        var layouts: [LayoutMode] = []
    }
}

// The labels that the rows of a view show, in their order (SettingRowLabels). The view shows in a
// window that is never ordered front, until it gives its labels.
@MainActor
func shownLabels(_ view: some View) async -> [String] {
    UITestApp.prepare()
    let seen = LabelsSeen()
    let host = NSHostingView(
        rootView: view.onPreferenceChange(SettingRowLabels.self) { labels in seen.set(labels) })
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 720, height: 900), styleMask: [.titled],
        backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    defer { window.close() }
    await render(host) { !seen.labels.isEmpty }
    return seen.labels
}

// The labels of the last preference change.
private final class LabelsSeen: Sendable {
    private let value = Mutex<[String]>([])

    var labels: [String] { value.withLock { $0 } }

    func set(_ labels: [String]) {
        value.withLock { $0 = labels }
    }
}
